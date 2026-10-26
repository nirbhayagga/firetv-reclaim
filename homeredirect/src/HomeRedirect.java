import android.app.IActivityController;
import android.content.ComponentName;
import android.content.Intent;
import android.content.pm.ActivityInfo;
import android.content.pm.ResolveInfo;
import android.net.Uri;
import android.os.Handler;
import android.os.HandlerThread;
import android.os.SystemClock;
import android.view.InputEvent;
import android.view.KeyEvent;

import java.io.BufferedReader;
import java.io.ByteArrayOutputStream;
import java.io.File;
import java.io.FileDescriptor;
import java.io.FileInputStream;
import java.io.FileOutputStream;
import java.io.IOException;
import java.io.FileReader;
import java.io.InputStreamReader;
import java.io.PrintStream;
import java.lang.reflect.Method;
import java.text.SimpleDateFormat;
import java.util.ArrayList;
import java.util.Arrays;
import java.util.Date;
import java.util.List;
import java.util.Locale;
import java.util.concurrent.atomic.AtomicBoolean;
import java.util.regex.Matcher;
import java.util.regex.Pattern;

/**
 * Runs as the adb shell user via app_process and registers as Android's activity controller, which
 * lets it veto activity starts. Matching starts (Amazon's home screen, the remote's app buttons) are
 * cancelled and a replacement is launched instead. If this process dies, the activity manager drops
 * the controller on its next call and the TV behaves as stock again.
 *
 * Usage: app_process /system/bin HomeRedirect <rules.conf> [-v]
 */
public final class HomeRedirect extends IActivityController.Stub {
    private static final String AMAZON_HOME = "com.amazon.tv.launcher";
    private static final String APPSTORE = "com.amazon.venezia";
    private static final String SHELL = "com.android.shell"; // the package of the uid this runs as
    private static final File OFF_SWITCH = new File("/data/local/tmp/homeredirect.off");
    private static final long DEBOUNCE_MS = 800;
    private static final long BROKEN_RULE_PASS_MS = 60_000;
    // A remote button counts for starts within this long after its press.
    private static final long KEY_WINDOW_MS = 1500;
    // The press is logged a few ms before Fire OS starts the activity; allow the log reader to catch up.
    private static final long KEY_GRACE_MS = 40;
    // Fire OS starts a button's activity right as it's released; a press nothing started by this long
    // after its release (e.g. the Alexa button, which only opens an overlay) runs its rule directly.
    private static final long KEY_UP_WAIT_MS = 300;
    // com.amazon.tv.devicecontrol logs every remote button press and release (real presses only).
    private static final String KEY_LOG_MARK = "notify callbacks: KeyEvent";
    private static final String KEY_LOG_REGEX = KEY_LOG_MARK + " . action=ACTION_(DOWN|UP), keyCode=KEYCODE_";
    private static final Pattern KEY_LOG = Pattern.compile("action=ACTION_(DOWN|UP), keyCode=KEYCODE_(\\w+).*downTime=(\\d+)");
    private static final String[] EXPECTED_METHODS = {
        "activityResuming/1", "activityStarting/2", "appCrashed/6",
        "appEarlyNotResponding/3", "appNotResponding/3", "systemNotResponding/1",
    };

    /** One config line: "<when> <then>". See rules.conf for the format. */
    private static final class Rule {
        final String when;
        final String pkg;
        final String contains;
        final String key;
        final String target;
        long lastLaunch;
        long brokenUntil;

        Rule(String when, String target) {
            this.when = when;
            this.target = target;
            if (when.equals("home")) {
                pkg = AMAZON_HOME;
                contains = null;
                key = null;
            } else if (when.startsWith("key:")) {
                pkg = null;
                contains = null;
                key = when.substring(4);
            } else {
                int bar = when.indexOf('|');
                pkg = bar < 0 ? when : when.substring(0, bar);
                contains = bar < 0 ? null : when.substring(bar + 1);
                key = null;
            }
        }

        boolean isHome() {
            return when.equals("home");
        }

        boolean matches(Intent intent, String startingPkg, long now) {
            if (key != null || now < brokenUntil || !pkg.equals(startingPkg)) return false;
            if (isHome()) return isAmazonHome(intent, startingPkg);
            return contains == null || intent.toUri(0).contains(contains);
        }
    }

    private final File confFile;
    private final boolean verbose;
    private final Handler launcher;
    private final Object am;
    private final Method startActivityAsUser;
    private final AtomicBoolean selfStart = new AtomicBoolean();
    private volatile List<Rule> rules = new ArrayList<>();
    private long confModified = -1;

    // Last remote button seen in the log, consumed by the first start that follows it.
    private final Object keyLock = new Object();
    private String pressedKey;
    private long pressedAt;
    private long pressedDownTime = -1;

    private HomeRedirect(File confFile, boolean verbose, Handler launcher, Object am) throws Exception {
        this.confFile = confFile;
        this.verbose = verbose;
        this.launcher = launcher;
        this.am = am;
        Method found = null;
        for (Method m : am.getClass().getMethods()) {
            int n = m.getParameterTypes().length;
            if (m.getName().equals("startActivityAsUser") && (n == 11 || n == 12)) found = m;
        }
        if (found == null) throw new IllegalStateException("startActivityAsUser(11 or 12 args) not found");
        startActivityAsUser = found;
        reloadIfChanged();
    }

    static boolean isAmazonHome(Intent intent, String pkg) {
        if (!AMAZON_HOME.equals(pkg)) return false;
        ComponentName c = intent.getComponent();
        return intent.hasCategory(Intent.CATEGORY_HOME) || (c != null && c.getClassName().contains("HomeActivity"));
    }

    @Override
    public boolean activityStarting(Intent intent, String pkg) {
        if (selfStart.get()) return true;
        if (verbose) log("start " + pkg + " " + intent.toUri(0));
        if (OFF_SWITCH.exists()) return true;
        reloadIfChanged();
        long now = SystemClock.uptimeMillis();
        List<Rule> current = rules;

        // Fire OS sends the app buttons to the Appstore (app not installed) or to Amazon's home.
        boolean maybeButton = APPSTORE.equals(pkg) || isAmazonHome(intent, pkg);
        String key = takePressedKey(maybeButton && hasKeyRules(current));
        if (key != null) {
            for (Rule r : current) {
                if (key.equals(r.key) && now >= r.brokenUntil) {
                    launch(r, now);
                    return false;
                }
            }
        }
        for (Rule r : current) {
            if (r.matches(intent, pkg, now)) {
                launch(r, now);
                return false;
            }
        }
        return true;
    }

    @Override
    public boolean activityResuming(String pkg) {
        // Amazon's home also comes back without a start, e.g. when the last app task closes.
        if (selfStart.get() || !AMAZON_HOME.equals(pkg) || OFF_SWITCH.exists()) return true;
        long now = SystemClock.uptimeMillis();
        for (Rule r : rules) {  // first match wins, as in activityStarting
            if (r.isHome() && now >= r.brokenUntil) {
                launch(r, now);
                break;
            }
        }
        return true;
    }

    // The remaining callbacks return the values that mean "handle it normally".
    @Override
    public boolean appCrashed(String processName, int pid, String shortMsg, String longMsg, long timeMillis, String stackTrace) {
        return true;
    }

    @Override
    public int appEarlyNotResponding(String processName, int pid, String annotation) {
        return 0;
    }

    @Override
    public int appNotResponding(String processName, int pid, String processStats) {
        return 0;
    }

    @Override
    public int systemNotResponding(String msg) {
        return -1;
    }

    private static boolean hasKeyRules(List<Rule> list) {
        for (Rule r : list) {
            if (r.key != null) return true;
        }
        return false;
    }

    private Rule keyRule(String key) {
        for (Rule r : rules) {
            if (key.equals(r.key)) return r;
        }
        return null;
    }

    /** Runs a button's rule when the press started nothing that activityStarting could replace. */
    private void keyReleased(Rule r, long downTime) {
        synchronized (keyLock) {
            // A start took the press (pressedKey cleared), or a newer press replaced it.
            if (pressedKey == null || downTime != pressedDownTime) return;
            pressedKey = null;
        }
        long now = SystemClock.uptimeMillis();
        if (OFF_SWITCH.exists() || now < r.brokenUntil) return;
        launch(r, now);
    }

    /** Returns the button pressed just before this start, waiting briefly for the log if asked to. */
    private String takePressedKey(boolean waitForLog) {
        long deadline = SystemClock.uptimeMillis() + (waitForLog ? KEY_GRACE_MS : 0);
        synchronized (keyLock) {
            while (true) {
                long now = SystemClock.uptimeMillis();
                if (pressedKey != null && now - pressedAt <= KEY_WINDOW_MS) {
                    String key = pressedKey;
                    pressedKey = null;
                    return key;
                }
                if (now >= deadline) return null;
                try {
                    keyLock.wait(deadline - now);
                } catch (InterruptedException e) {
                    return null;
                }
            }
        }
    }

    /** Killing the helper leaves its logcat child running; stop the ones earlier runs left behind. */
    private static void killStaleWatchers() {
        File[] procs = new File("/proc").listFiles();
        if (procs == null) return;
        int killed = 0;
        for (File dir : procs) {
            if (!dir.getName().matches("\\d+")) continue;
            try {
                String stat = readFile(new File(dir, "stat"));
                String ppid = stat.substring(stat.lastIndexOf(')') + 2).split(" ")[1];
                if (ppid.equals("1") && readFile(new File(dir, "cmdline")).contains(KEY_LOG_MARK)) {
                    android.os.Process.killProcess(Integer.parseInt(dir.getName()));
                    killed++;
                }
            } catch (Exception e) {
                // gone already, or not ours to read
            }
        }
        if (killed > 0) log("stopped " + killed + " key watcher(s) left by earlier runs");
    }

    private static String readFile(File f) throws IOException {
        FileInputStream in = new FileInputStream(f);
        try {
            ByteArrayOutputStream out = new ByteArrayOutputStream();
            byte[] buf = new byte[4096];
            for (int n; (n = in.read(buf)) > 0; ) out.write(buf, 0, n);
            return out.toString("UTF-8");
        } finally {
            in.close();
        }
    }

    /** Follows the log for remote button presses and releases. */
    private void watchKeys() {
        while (true) {
            Process p = null;
            try {
                p = new ProcessBuilder("logcat", "-b", "main", "-T", "1", "-v", "brief", "-e", KEY_LOG_REGEX)
                        .redirectErrorStream(true).start();
                long startedAt = SystemClock.uptimeMillis();
                BufferedReader in = new BufferedReader(new InputStreamReader(p.getInputStream()));
                String line;
                while ((line = in.readLine()) != null) {
                    // -T 1 replays the newest old match first; that press is history.
                    if (SystemClock.uptimeMillis() - startedAt < 500) continue;
                    Matcher m = KEY_LOG.matcher(line);
                    if (!m.find()) continue;
                    String key = m.group(2);
                    long downTime = Long.parseLong(m.group(3));
                    if (m.group(1).equals("UP")) {
                        Rule r = keyRule(key);
                        if (r != null) launcher.postDelayed(new KeyUp(this, r, downTime), KEY_UP_WAIT_MS);
                        continue;
                    }
                    synchronized (keyLock) {
                        if (downTime == pressedDownTime) continue; // held down: repeats keep the downTime
                        pressedDownTime = downTime;
                        pressedKey = key;
                        pressedAt = SystemClock.uptimeMillis();
                        keyLock.notifyAll();
                    }
                    if (verbose) log("button " + key);
                }
            } catch (Exception e) {
                log("key watcher: " + e);
            } finally {
                if (p != null) p.destroy();
            }
            SystemClock.sleep(2000);
        }
    }

    /** Called on a binder thread while the activity manager waits, so the real work is posted. */
    private void launch(final Rule r, long now) {
        synchronized (r) {
            if (now - r.lastLaunch < DEBOUNCE_MS) return;
            r.lastLaunch = now;
        }
        launcher.post(new Launch(this, r));
    }

    // Static on purpose: javac 25 marks the hidden outer-instance parameter of inner classes in a way d8 crashes on.
    private static final class Launch implements Runnable {
        private final HomeRedirect owner;
        private final Rule rule;

        Launch(HomeRedirect owner, Rule rule) {
            this.owner = owner;
            this.rule = rule;
        }

        @Override
        public void run() {
            int res = owner.startTarget(rule.target, !rule.isHome());
            log(rule.when + " -> " + rule.target + " (" + res + ")");
            if (res < 0) {
                rule.brokenUntil = SystemClock.uptimeMillis() + BROKEN_RULE_PASS_MS;
                log("start failed, letting '" + rule.when + "' through for 60s");
            }
        }
    }

    private static final class KeyUp implements Runnable {
        private final HomeRedirect owner;
        private final Rule rule;
        private final long downTime;

        KeyUp(HomeRedirect owner, Rule rule, long downTime) {
            this.owner = owner;
            this.rule = rule;
            this.downTime = downTime;
        }

        @Override
        public void run() {
            owner.keyReleased(rule, downTime);
        }
    }

    /** Starts a rule's target. A missing app opens its Appstore page when the rule is a button's; the
     * home rule returns -1 instead, so Amazon's home gets through rather than an Appstore page you can't leave. */
    private int startTarget(String target, boolean appstoreFallback) {
        if (target.startsWith("key:")) return injectKey(target.substring(4));
        if (target.startsWith("view:")) {
            return start(new Intent(Intent.ACTION_VIEW, Uri.parse(target.substring(5))));
        }
        Intent i = new Intent(Intent.ACTION_MAIN);
        if (target.contains("/")) {
            i.setComponent(ComponentName.unflattenFromString(target));
            return start(i);
        }
        ComponentName c = launchActivity(target);
        if (c == null) {
            if (!appstoreFallback) {
                log("no launcher activity in " + target + " (not installed?)");
                return -1;
            }
            // Not installed: open its Appstore page, so the button does something (press Get) instead of nothing.
            log("no launcher activity in " + target + " (not installed?), opening its Appstore page");
            return start(new Intent(Intent.ACTION_VIEW, Uri.parse("amzn://apps/android?p=" + target)));
        }
        i.setComponent(c);
        return start(i);
    }

    /**
     * The TV (else phone) launcher activity of a package. Starting an intent with only the package set
     * matches just activities that also declare CATEGORY_DEFAULT, which launcher activities rarely do.
     */
    private static ComponentName launchActivity(String pkg) {
        try {
            Object pm = Class.forName("android.app.ActivityThread").getMethod("getPackageManager").invoke(null);
            Method query = null;
            for (Method m : pm.getClass().getMethods()) {
                if (m.getName().equals("queryIntentActivities") && m.getParameterTypes().length == 4) query = m;
            }
            if (query == null) throw new IllegalStateException("queryIntentActivities(4 args) not found");
            for (String category : new String[] {Intent.CATEGORY_LEANBACK_LAUNCHER, Intent.CATEGORY_LAUNCHER}) {
                Intent i = new Intent(Intent.ACTION_MAIN).addCategory(category).setPackage(pkg);
                Object slice = query.invoke(pm, i, null, 0, 0);
                List<?> found = (List<?>) slice.getClass().getMethod("getList").invoke(slice);
                if (!found.isEmpty()) {
                    ActivityInfo a = ((ResolveInfo) found.get(0)).activityInfo;
                    return new ComponentName(a.packageName, a.name);
                }
            }
        } catch (Exception e) {
            log("resolve error: " + e);
        }
        return null;
    }

    private int start(Intent i) {
        i.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK | Intent.FLAG_ACTIVITY_RESET_TASK_IF_NEEDED);
        selfStart.set(true);
        try {
            // Android 11 added callingFeatureId after callingPackage, and wants the package to match our uid.
            Object[] args = startActivityAsUser.getParameterTypes().length == 12
                    ? new Object[] {null, SHELL, null, i, null, null, null, 0, 0, null, null, 0}
                    : new Object[] {null, SHELL, i, null, null, null, 0, 0, null, null, 0};
            return (Integer) startActivityAsUser.invoke(am, args);
        } catch (Exception e) {
            log("start error: " + e.getCause());
            return -100;
        } finally {
            selfStart.set(false);
        }
    }

    /** Sends a key press the way `input keyevent` does, e.g. TV_INPUT_HDMI_1. */
    private static int injectKey(String name) {
        int code = KeyEvent.keyCodeFromString("KEYCODE_" + name);
        if (code == KeyEvent.KEYCODE_UNKNOWN) return -3;
        try {
            Class<?> imClass = Class.forName("android.hardware.input.InputManager");
            Object im = imClass.getMethod("getInstance").invoke(null);
            Method inject = imClass.getMethod("injectInputEvent", InputEvent.class, int.class);
            long t = SystemClock.uptimeMillis();
            inject.invoke(im, new KeyEvent(t, t, KeyEvent.ACTION_DOWN, code, 0), 0);
            inject.invoke(im, new KeyEvent(t, t, KeyEvent.ACTION_UP, code, 0), 0);
            return 0;
        } catch (Exception e) {
            log("inject error: " + e);
            return -101;
        }
    }

    private synchronized void reloadIfChanged() {
        long modified = confFile.lastModified();
        if (modified == confModified) return;
        confModified = modified;
        List<Rule> parsed = new ArrayList<>();
        try (BufferedReader in = new BufferedReader(new FileReader(confFile))) {
            String line;
            while ((line = in.readLine()) != null) {
                int hash = line.indexOf('#');
                String[] parts = (hash < 0 ? line : line.substring(0, hash)).trim().split("\\s+");
                if (parts.length == 2) parsed.add(new Rule(parts[0], parts[1]));
            }
        } catch (Exception e) {
            log("can't read " + confFile + ": " + e);
        }
        rules = parsed;
        log("loaded " + parsed.size() + " rule(s)");
    }

    private static void log(String msg) {
        String ts = new SimpleDateFormat("MM-dd HH:mm:ss.SSS", Locale.US).format(new Date());
        System.out.println(ts + " " + msg);
    }

    /** Refuse to register unless the hidden interface is exactly the stock Android 7.1 one. */
    private static void verifyInterface() {
        List<String> actual = new ArrayList<>();
        for (Method m : IActivityController.class.getDeclaredMethods()) {
            actual.add(m.getName() + "/" + m.getParameterTypes().length);
        }
        String[] sorted = actual.toArray(new String[0]);
        Arrays.sort(sorted);
        if (!Arrays.equals(sorted, EXPECTED_METHODS)) {
            log("IActivityController differs from stock 7.1, refusing to run: " + actual);
            System.exit(2);
        }
    }

    public static void main(String[] args) throws Exception {
        System.setOut(new PrintStream(new FileOutputStream(FileDescriptor.out), true));
        if (args.length < 1) {
            System.out.println("usage: HomeRedirect <rules.conf> [-v]");
            System.exit(1);
        }
        verifyInterface();
        HandlerThread thread = new HandlerThread("launcher");
        thread.start();
        Object am = Class.forName("android.app.ActivityManagerNative").getMethod("getDefault").invoke(null);
        final HomeRedirect controller = new HomeRedirect(new File(args[0]),
                args.length > 1 && args[1].equals("-v"), new Handler(thread.getLooper()), am);
        killStaleWatchers();
        Thread keys = new Thread(new KeyWatch(controller), "keys");
        keys.setDaemon(true);
        keys.start();
        am.getClass().getMethod("setActivityController", IActivityController.class, boolean.class)
                .invoke(am, controller, false);
        log("registered as activity controller");
        Object park = new Object();
        synchronized (park) {
            park.wait();
        }
    }

    private static final class KeyWatch implements Runnable {
        private final HomeRedirect owner;

        KeyWatch(HomeRedirect owner) {
            this.owner = owner;
        }

        @Override
        public void run() {
            owner.watchKeys();
        }
    }
}
