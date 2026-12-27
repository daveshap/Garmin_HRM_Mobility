import Toybox.Application;
import Toybox.Lang;
import Toybox.WatchUi;

class MobilityApp extends Application.AppBase {
    private var mSession as MobilitySession?;

    public function initialize() {
        AppBase.initialize();
    }

    public function onStart(state as Dictionary?) as Void {
        mSession = new MobilitySession();
        (mSession as MobilitySession).startAppServices();
    }

    public function onStop(state as Dictionary?) as Void {
        if (mSession != null) {
            (mSession as MobilitySession).stopAppServices();
        }
    }

    public function getInitialView() as [Views] or [Views, InputDelegates] {
        if (mSession == null) {
            mSession = new MobilitySession();
        }
        var sess = mSession as MobilitySession;
        return [new MobilityView(sess), new MobilityDelegate(sess)];
    }
}
