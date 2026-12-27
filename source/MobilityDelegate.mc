import Toybox.Lang;
import Toybox.System;
import Toybox.WatchUi;

// Single-Detent FR965 Touchscreen + 5-Button Input Delegate, Tune Mobility Menu2, and Pause Menu2.
class MobilityDelegate extends WatchUi.BehaviorDelegate {
    public static const DRAG_SWIPE_THRESHOLD_PX = 68;
    public static const TOUCH_TURN_COOLDOWN_MS  = 450;

    private var mSession as MobilitySession;
    private var mDragStartX as Number? = null;
    private var mDragStartY as Number? = null;
    private var mDragConsumed as Boolean = false;
    private var mSwipeSuppressedForGesture as Boolean = false;
    private var mLastTouchTurnAtMs as Number? = null;

    public function initialize(session as MobilitySession) {
        BehaviorDelegate.initialize();
        mSession = session;
    }

    public function onSelect() as Boolean {
        return false;
    }

    public function onBack() as Boolean {
        mSession.notifyUserInteraction(System.getTimer());
        var ph = mSession.phase();
        if (ph == MobilitySession.PHASE_ACTIVE) {
            mSession.pauseSession();
            pushPauseMenu();
            return true;
        }
        if (ph == MobilitySession.PHASE_PAUSED) {
            pushPauseMenu();
            return true;
        }
        return false;
    }

    public function onMenu() as Boolean {
        mSession.notifyUserInteraction(System.getTimer());
        var ph = mSession.phase();
        if (ph == MobilitySession.PHASE_LOBBY) {
            pushLobbyTuneMenu();
            return true;
        }
        if (ph == MobilitySession.PHASE_ACTIVE) {
            mSession.pauseSession();
            pushPauseMenu();
            return true;
        }
        if (ph == MobilitySession.PHASE_PAUSED) {
            pushPauseMenu();
            return true;
        }
        return false;
    }

    public function onNextPage() as Boolean {
        mSession.notifyUserInteraction(System.getTimer());
        return stepByDirection(1);
    }

    public function onPreviousPage() as Boolean {
        mSession.notifyUserInteraction(System.getTimer());
        return stepByDirection(-1);
    }

    public function stepByDirection(dir as Number) as Boolean {
        var ph = mSession.phase();
        if (ph == MobilitySession.PHASE_LOBBY) {
            mSession.stepMode(dir);
            return true;
        }
        if (ph == MobilitySession.PHASE_ACTIVE || ph == MobilitySession.PHASE_PAUSED) {
            if (dir >= 0) {
                mSession.nextPage();
            } else {
                mSession.prevPage();
            }
            return true;
        }
        if (ph == MobilitySession.PHASE_SAVED) {
            if (dir >= 0) {
                mSession.nextSummaryPage();
            } else {
                mSession.prevSummaryPage();
            }
            return true;
        }
        return false;
    }

    // Single-detent touch page turner: guarantees 1 swipe = 1 page across all 4 active pages & 3 summary pages.
    public function handleTouchTurn(dir as Number, nowMs as Number) as Boolean {
        mSession.notifyUserInteraction(nowMs);
        if (mLastTouchTurnAtMs != null && Fmt.elapsedMs(nowMs, mLastTouchTurnAtMs) < TOUCH_TURN_COOLDOWN_MS) {
            return true;
        }
        var ph = mSession.phase();
        var turned = stepByDirection(dir);
        if (turned) {
            mLastTouchTurnAtMs = nowMs;
            if (ph != MobilitySession.PHASE_LOBBY) {
                mSession.hrm.feedbackTick();
            }
        }
        return turned;
    }

    public function onKey(keyEvent as WatchUi.KeyEvent) as Boolean {
        mSession.notifyUserInteraction(System.getTimer());
        var key = keyEvent.getKey();
        if (key == WatchUi.KEY_ENTER) {
            var ph = mSession.phase();
            if (ph == MobilitySession.PHASE_LOBBY) {
                mSession.requestStartFromLobby();
                return true;
            }
            if (ph == MobilitySession.PHASE_ACTIVE) {
                mSession.pauseSession();
                pushPauseMenu();
                return true;
            }
            if (ph == MobilitySession.PHASE_PAUSED) {
                pushPauseMenu();
                return true;
            }
            if (ph == MobilitySession.PHASE_SAVED) {
                mSession.returnToLobby();
                return true;
            }
        }
        return false;
    }

    public function onTap(clickEvent as WatchUi.ClickEvent) as Boolean {
        var nowMs = System.getTimer();
        mSession.notifyUserInteraction(nowMs);
        if (mLastTouchTurnAtMs != null && Fmt.elapsedMs(nowMs, mLastTouchTurnAtMs) < 350) {
            return true;
        }
        var coords = clickEvent.getCoordinates();
        var x = coords[0];
        var y = coords[1];
        var ph = mSession.phase();

        if (ph == MobilitySession.PHASE_LOBBY) {
            if (y <= 140) {
                mSession.hrm.reconnectNow(true);
                return true;
            }
            if (y >= 144 && y <= 256) {
                mSession.stepMode((x < 227) ? -1 : 1);
                return true;
            }
            if (y >= 260 && y <= 320) {
                if (x < 227) {
                    mSession.cycleDuration();
                } else {
                    mSession.cycleHoldCue();
                }
                return true;
            }
            if (y >= 324) {
                mSession.requestStartFromLobby();
                return true;
            }
            return false;
        }

        if (ph == MobilitySession.PHASE_ACTIVE || ph == MobilitySession.PHASE_PAUSED) {
            if (y <= 76 && !mSession.hrm.isConnected()) {
                mSession.hrm.reconnectNow(true);
                return true;
            }
            if (ph == MobilitySession.PHASE_PAUSED) {
                pushPauseMenu();
                return true;
            }
            return false;
        }

        if (ph == MobilitySession.PHASE_SAVED) {
            if (mSession.summaryPage() == MobilitySession.SUMMARY_DONE && y >= 295) {
                mSession.returnToLobby();
                return true;
            }
            mSession.nextSummaryPage();
            return true;
        }
        return false;
    }

    public function onSwipe(swipeEvent as WatchUi.SwipeEvent) as Boolean {
        var nowMs = System.getTimer();
        if (mSwipeSuppressedForGesture) {
            mSwipeSuppressedForGesture = false;
            return true;
        }
        var dir = swipeEvent.getDirection();
        if (dir == WatchUi.SWIPE_UP || dir == WatchUi.SWIPE_LEFT) {
            return handleTouchTurn(1, nowMs);
        }
        if (dir == WatchUi.SWIPE_DOWN || dir == WatchUi.SWIPE_RIGHT) {
            return handleTouchTurn(-1, nowMs);
        }
        return false;
    }

    public function onDrag(dragEvent as WatchUi.DragEvent) as Boolean {
        var type = dragEvent.getType();
        var coords = dragEvent.getCoordinates();
        if (type == WatchUi.DRAG_TYPE_START) {
            mDragStartX = coords[0];
            mDragStartY = coords[1];
            mDragConsumed = false;
            mSwipeSuppressedForGesture = false;
            return false;
        }
        if (type == WatchUi.DRAG_TYPE_STOP) {
            var wasConsumed = mDragConsumed;
            mDragStartX = null;
            mDragStartY = null;
            mDragConsumed = false;
            return wasConsumed;
        }
        if (mDragConsumed || mDragStartX == null || mDragStartY == null) {
            return mDragConsumed;
        }
        var dx = coords[0] - (mDragStartX as Number);
        var dy = coords[1] - (mDragStartY as Number);
        var adx = dx.abs();
        var ady = dy.abs();
        if (adx >= DRAG_SWIPE_THRESHOLD_PX || ady >= DRAG_SWIPE_THRESHOLD_PX) {
            mDragConsumed = true;
            mSwipeSuppressedForGesture = true;
            var nowMs = System.getTimer();
            if (ady >= adx) {
                return handleTouchTurn((dy < 0) ? 1 : -1, nowMs);
            }
            return handleTouchTurn((dx < 0) ? 1 : -1, nowMs);
        }
        return false;
    }

    public function simulateDragThenTrailingSwipeForTest(
        startX as Number,
        startY as Number,
        endX as Number,
        endY as Number,
        nowMs as Number
    ) as Void {
        mDragStartX = startX;
        mDragStartY = startY;
        mDragConsumed = false;
        mSwipeSuppressedForGesture = false;

        var dx = endX - startX;
        var dy = endY - startY;
        if (dx.abs() >= DRAG_SWIPE_THRESHOLD_PX || dy.abs() >= DRAG_SWIPE_THRESHOLD_PX) {
            mDragConsumed = true;
            mSwipeSuppressedForGesture = true;
            if (dy.abs() >= dx.abs()) {
                handleTouchTurn((dy < 0) ? 1 : -1, nowMs);
            } else {
                handleTouchTurn((dx < 0) ? 1 : -1, nowMs);
            }
        }
        mDragStartX = null;
        mDragStartY = null;
        mDragConsumed = false;
        if (mSwipeSuppressedForGesture) {
            mSwipeSuppressedForGesture = false;
        } else {
            handleTouchTurn((dy < 0) ? 1 : -1, nowMs + 40);
        }
    }

    public function pushPauseMenu() as Void {
        var menu = new WatchUi.Menu2({ :title => "Paused" });
        menu.addItem(new WatchUi.MenuItem(WatchUi.loadResource(Rez.Strings.MenuResume) as String, null, :resume, null));
        menu.addItem(new WatchUi.MenuItem(WatchUi.loadResource(Rez.Strings.MenuSave) as String, null, :save, null));
        if (!mSession.hrm.isConnected()) {
            menu.addItem(new WatchUi.MenuItem(WatchUi.loadResource(Rez.Strings.MenuReconnect) as String, null, :reconnect, null));
        }
        menu.addItem(new WatchUi.MenuItem("Hold Haptics", MobilityMode.cueMenuLabel(mSession.holdCueIndex()), :cycleCue, null));
        menu.addItem(new WatchUi.MenuItem("Screen Hold", mSession.keepAwakeEnabled() ? "Max Awake" : "Standard", :toggleKeepAwake, null));
        menu.addItem(new WatchUi.MenuItem(WatchUi.loadResource(Rez.Strings.MenuDiscard) as String, null, :discard, null));
        WatchUi.pushView(menu, new MobilityPauseMenuDelegate(mSession), WatchUi.SLIDE_UP);
    }

    public function pushLobbyTuneMenu() as Void {
        var menu = new WatchUi.Menu2({ :title => "Tune Mobility" });
        menu.addItem(new WatchUi.MenuItem("Workout Mode", MobilityMode.modeTitle(mSession.mode()), :cycleMode, null));
        menu.addItem(new WatchUi.MenuItem("Target Time", MobilitySession.durationLabelForIndex(mSession.durationIndex()), :cycleDur, null));
        menu.addItem(new WatchUi.MenuItem("Hold Haptics", MobilityMode.cueMenuLabel(mSession.holdCueIndex()), :cycleCue, null));
        menu.addItem(new WatchUi.MenuItem("Screen Hold", mSession.keepAwakeEnabled() ? "Max Awake" : "Standard", :toggleKeepAwake, null));
        menu.addItem(new WatchUi.MenuItem(WatchUi.loadResource(Rez.Strings.MenuReconnect) as String, null, :reconnect, null));
        menu.addItem(new WatchUi.MenuItem(WatchUi.loadResource(Rez.Strings.MenuClearStrap) as String, null, :clearStrap, null));
        WatchUi.pushView(menu, new MobilityTuneMenuDelegate(mSession), WatchUi.SLIDE_UP);
    }
}

class MobilityPauseMenuDelegate extends WatchUi.Menu2InputDelegate {
    private var mSession as MobilitySession;

    public function initialize(session as MobilitySession) {
        Menu2InputDelegate.initialize();
        mSession = session;
    }

    public function onSelect(item as WatchUi.MenuItem) as Void {
        var id = item.getId();
        if (id == :resume) {
            WatchUi.popView(WatchUi.SLIDE_DOWN);
            mSession.resumeSession();
        } else if (id == :save) {
            WatchUi.popView(WatchUi.SLIDE_DOWN);
            mSession.saveSession();
        } else if (id == :reconnect) {
            WatchUi.popView(WatchUi.SLIDE_DOWN);
            mSession.hrm.reconnectNow(true);
        } else if (id == :cycleCue) {
            mSession.cycleHoldCue();
            item.setSubLabel(MobilityMode.cueMenuLabel(mSession.holdCueIndex()));
        } else if (id == :toggleKeepAwake) {
            mSession.toggleKeepAwake();
            item.setSubLabel(mSession.keepAwakeEnabled() ? "Max Awake" : "Standard");
        } else if (id == :discard) {
            var prompt = WatchUi.loadResource(Rez.Strings.ConfirmDiscard) as String;
            WatchUi.pushView(
                new WatchUi.Confirmation(prompt),
                new MobilityDiscardConfirmDelegate(mSession),
                WatchUi.SLIDE_IMMEDIATE
            );
        }
    }

    public function onBack() as Void {
        WatchUi.popView(WatchUi.SLIDE_DOWN);
    }
}

class MobilityDiscardConfirmDelegate extends WatchUi.ConfirmationDelegate {
    private var mSession as MobilitySession;

    public function initialize(session as MobilitySession) {
        ConfirmationDelegate.initialize();
        mSession = session;
    }

    public function onResponse(response as WatchUi.Confirm) as Boolean {
        if (response == WatchUi.CONFIRM_YES) {
            WatchUi.popView(WatchUi.SLIDE_IMMEDIATE);
            mSession.discardSession();
            return true;
        }
        return false;
    }
}

class MobilityTuneMenuDelegate extends WatchUi.Menu2InputDelegate {
    private var mSession as MobilitySession;

    public function initialize(session as MobilitySession) {
        Menu2InputDelegate.initialize();
        mSession = session;
    }

    public function onSelect(item as WatchUi.MenuItem) as Void {
        var id = item.getId();
        if (id == :cycleMode) {
            mSession.stepMode(1);
            item.setSubLabel(MobilityMode.modeTitle(mSession.mode()));
        } else if (id == :cycleDur) {
            mSession.cycleDuration();
            item.setSubLabel(MobilitySession.durationLabelForIndex(mSession.durationIndex()));
        } else if (id == :cycleCue) {
            mSession.cycleHoldCue();
            item.setSubLabel(MobilityMode.cueMenuLabel(mSession.holdCueIndex()));
        } else if (id == :toggleKeepAwake) {
            mSession.toggleKeepAwake();
            item.setSubLabel(mSession.keepAwakeEnabled() ? "Max Awake" : "Standard");
        } else if (id == :reconnect) {
            WatchUi.popView(WatchUi.SLIDE_DOWN);
            mSession.hrm.reconnectNow(true);
        } else if (id == :clearStrap) {
            WatchUi.popView(WatchUi.SLIDE_DOWN);
            mSession.hrm.clearSavedStrap();
        }
    }
}
