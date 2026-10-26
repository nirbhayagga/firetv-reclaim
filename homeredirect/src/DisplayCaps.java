import android.media.MediaCodecInfo;
import android.media.MediaCodecList;
import android.view.Display;

/**
 * Prints what the device can show, so scripts can pick screensaver video quality:
 * "width=3840 height=2160 hdr=hdr10,hlg hevc=1". Width and height are the largest display mode
 * (for a stick, what the connected TV accepts); hevc counts hardware decoders only.
 * Run: CLASSPATH=homeredirect.dex app_process /system/bin DisplayCaps
 */
public class DisplayCaps {
    public static void main(String[] args) throws Exception {
        Class<?> global = Class.forName("android.hardware.display.DisplayManagerGlobal");
        Object info = global.getMethod("getDisplayInfo", int.class)
                .invoke(global.getMethod("getInstance").invoke(null), Display.DEFAULT_DISPLAY);

        int width = 0, height = 0;
        for (Display.Mode m : (Display.Mode[]) info.getClass().getField("supportedModes").get(info)) {
            if (m.getPhysicalHeight() > height) {
                width = m.getPhysicalWidth();
                height = m.getPhysicalHeight();
            }
        }

        StringBuilder hdr = new StringBuilder();
        Display.HdrCapabilities caps = (Display.HdrCapabilities) info.getClass().getField("hdrCapabilities").get(info);
        if (caps != null) {
            for (int t : caps.getSupportedHdrTypes()) {
                if (t == Display.HdrCapabilities.HDR_TYPE_DOLBY_VISION) hdr.append(",dv");
                else if (t == Display.HdrCapabilities.HDR_TYPE_HDR10) hdr.append(",hdr10");
                else if (t == Display.HdrCapabilities.HDR_TYPE_HLG) hdr.append(",hlg");
            }
        }

        boolean hevc = false;
        for (MediaCodecInfo c : new MediaCodecList(MediaCodecList.REGULAR_CODECS).getCodecInfos()) {
            if (c.isEncoder() || c.getName().startsWith("OMX.google.") || c.getName().startsWith("c2.android.")) continue;
            for (String type : c.getSupportedTypes()) hevc |= type.equalsIgnoreCase("video/hevc");
        }

        System.out.println("width=" + width + " height=" + height
                + " hdr=" + (hdr.length() > 0 ? hdr.substring(1) : "none") + " hevc=" + (hevc ? 1 : 0));
    }
}
