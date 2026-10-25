package android.app;

import android.content.Intent;
import android.os.RemoteException;

// Compile-time stand-in for the hidden framework interface (verified identical on Fire OS 6.7.1.1).
// Not packaged into the dex: at runtime the device's own class is used.
public interface IActivityController extends android.os.IInterface {
    boolean activityStarting(Intent intent, String pkg) throws RemoteException;
    boolean activityResuming(String pkg) throws RemoteException;
    boolean appCrashed(String processName, int pid, String shortMsg, String longMsg, long timeMillis, String stackTrace) throws RemoteException;
    int appEarlyNotResponding(String processName, int pid, String annotation) throws RemoteException;
    int appNotResponding(String processName, int pid, String processStats) throws RemoteException;
    int systemNotResponding(String msg) throws RemoteException;

    abstract class Stub extends android.os.Binder implements IActivityController {
        public Stub() {}
        public android.os.IBinder asBinder() { return this; }
    }
}
