package com.limelight;

import android.view.InputDevice;
import android.view.MotionEvent;
import android.view.View;

import com.limelight.binding.input.capture.InputCaptureProvider;
import com.limelight.binding.input.touch.TouchContext;
import com.limelight.binding.input.touch.TrackpadContext;
import com.limelight.nvstream.NvConnection;
import com.limelight.preferences.PreferenceConfiguration;
import com.limelight.shadows.ShadowMoonBridge;

import org.junit.Before;
import org.junit.Test;
import org.junit.runner.RunWith;
import org.mockito.ArgumentCaptor;
import org.robolectric.RobolectricTestRunner;
import org.robolectric.annotation.Config;

import java.lang.reflect.Field;
import java.util.List;

import static org.junit.Assert.assertFalse;
import static org.junit.Assert.assertTrue;
import static org.mockito.ArgumentMatchers.any;
import static org.mockito.ArgumentMatchers.anyByte;
import static org.mockito.ArgumentMatchers.anyShort;
import static org.mockito.Mockito.atLeastOnce;
import static org.mockito.Mockito.mock;
import static org.mockito.Mockito.never;
import static org.mockito.Mockito.verify;
import static org.mockito.Mockito.when;

@RunWith(RobolectricTestRunner.class)
@Config(sdk = {33}, shadows = {ShadowMoonBridge.class})
public class GameTwoFingerSwipeScrollTest {

    private Game game;
    private NvConnection mockConn;
    private View mockView;
    private PreferenceConfiguration prefConfig;

    @Before
    public void setUp() throws Exception {
        game = new Game();
        mockConn = mock(NvConnection.class);
        mockView = mock(View.class);

        prefConfig = new PreferenceConfiguration();
        prefConfig.ignoreSynthEvents = false;
        prefConfig.trackpadSwapAxis = false;
        prefConfig.trackpadSensitivityX = 100;
        prefConfig.trackpadSensitivityY = 100;

        InputCaptureProvider mockCaptureProvider = mock(InputCaptureProvider.class);
        when(mockCaptureProvider.isCapturingActive()).thenReturn(true);
        when(mockCaptureProvider.eventHasRelativeMouseAxes(any(MotionEvent.class))).thenReturn(false);

        game.conn = mockConn;
        setField(game, "prefConfig", prefConfig);
        setField(game, "inputCaptureProvider", mockCaptureProvider);
        setField(game, "grabbedInput", true);
        setField(game, "isMixedMouseMode", true);
        initTrackpadContexts(false);
    }

    private void initTrackpadContexts(boolean swapAxis) throws Exception {
        TouchContext[] trackpadContextMap = (TouchContext[]) getField(game, "trackpadContextMap");
        for (int i = 0; i < trackpadContextMap.length; i++) {
            trackpadContextMap[i] = new TrackpadContext(mockConn, i, swapAxis, 100, 100);
        }
    }

    private MotionEvent mockSwipeEvent(int action, float x, float y, long eventTime, int classification) {
        MotionEvent event = mock(MotionEvent.class);
        when(event.getDeviceId()).thenReturn(1);
        when(event.getDevice()).thenReturn(null);
        when(event.getSource()).thenReturn(InputDevice.SOURCE_MOUSE);
        when(event.getPointerCount()).thenReturn(1);
        when(event.getActionIndex()).thenReturn(0);
        when(event.getActionMasked()).thenReturn(action);
        when(event.getAction()).thenReturn(action);
        when(event.getToolType(0)).thenReturn(MotionEvent.TOOL_TYPE_FINGER);
        when(event.getClassification()).thenReturn(classification);
        when(event.getX()).thenReturn(x);
        when(event.getY()).thenReturn(y);
        when(event.getX(0)).thenReturn(x);
        when(event.getY(0)).thenReturn(y);
        when(event.getEventTime()).thenReturn(eventTime);
        when(event.getHistorySize()).thenReturn(0);
        when(event.getButtonState()).thenReturn(0);
        when(event.getActionButton()).thenReturn(0);
        when(event.getFlags()).thenReturn(0);
        return event;
    }

    private static void setField(Object target, String name, Object value) throws Exception {
        Field field = target.getClass().getDeclaredField(name);
        field.setAccessible(true);
        field.set(target, value);
    }

    private static Object getField(Object target, String name) throws Exception {
        Field field = target.getClass().getDeclaredField(name);
        field.setAccessible(true);
        return field.get(target);
    }

    @Test
    public void twoFingerSwipeRelease_withClassificationStillSet_doesNotScrollBackwards() throws Exception {
        game.handleMotionEvent(mockView, mockSwipeEvent(
                MotionEvent.ACTION_DOWN, 500f, 500f, 1000L, MotionEvent.CLASSIFICATION_TWO_FINGER_SWIPE));
        game.handleMotionEvent(mockView, mockSwipeEvent(
                MotionEvent.ACTION_MOVE, 500f, 540f, 1016L, MotionEvent.CLASSIFICATION_TWO_FINGER_SWIPE));
        game.handleMotionEvent(mockView, mockSwipeEvent(
                MotionEvent.ACTION_MOVE, 500f, 580f, 1032L, MotionEvent.CLASSIFICATION_TWO_FINGER_SWIPE));
        game.handleMotionEvent(mockView, mockSwipeEvent(
                MotionEvent.ACTION_MOVE, 500f, 620f, 1048L, MotionEvent.CLASSIFICATION_TWO_FINGER_SWIPE));

        // On release, Android keeps CLASSIFICATION_TWO_FINGER_SWIPE and may report the original cursor position
        game.handleMotionEvent(mockView, mockSwipeEvent(
                MotionEvent.ACTION_UP, 500f, 500f, 1064L, MotionEvent.CLASSIFICATION_TWO_FINGER_SWIPE));

        ArgumentCaptor<Short> scrollCaptor = ArgumentCaptor.forClass(Short.class);
        verify(mockConn, atLeastOnce()).sendMouseHighResScroll(scrollCaptor.capture());

        List<Short> scrolls = scrollCaptor.getAllValues();
        for (short delta : scrolls) {
            assertTrue("Expected only positive scroll deltas, but got: " + scrolls, delta > 0);
        }
        assertFalse("pointerSwiping should be reset after ACTION_UP", (boolean) getField(game, "pointerSwiping"));
    }

    @Test
    public void consecutiveTwoFingerSwipes_doNotScrollBackwardsOnSecondSwipeStart() throws Exception {
        // First swipe
        game.handleMotionEvent(mockView, mockSwipeEvent(
                MotionEvent.ACTION_DOWN, 500f, 500f, 1000L, MotionEvent.CLASSIFICATION_TWO_FINGER_SWIPE));
        game.handleMotionEvent(mockView, mockSwipeEvent(
                MotionEvent.ACTION_MOVE, 500f, 560f, 1016L, MotionEvent.CLASSIFICATION_TWO_FINGER_SWIPE));
        game.handleMotionEvent(mockView, mockSwipeEvent(
                MotionEvent.ACTION_MOVE, 500f, 620f, 1032L, MotionEvent.CLASSIFICATION_TWO_FINGER_SWIPE));
        game.handleMotionEvent(mockView, mockSwipeEvent(
                MotionEvent.ACTION_UP, 500f, 620f, 1048L, MotionEvent.CLASSIFICATION_TWO_FINGER_SWIPE));

        assertFalse("pointerSwiping should be reset after first swipe", (boolean) getField(game, "pointerSwiping"));

        // Second swipe starting back at cursor position (500, 500)
        game.handleMotionEvent(mockView, mockSwipeEvent(
                MotionEvent.ACTION_DOWN, 500f, 500f, 1300L, MotionEvent.CLASSIFICATION_TWO_FINGER_SWIPE));
        game.handleMotionEvent(mockView, mockSwipeEvent(
                MotionEvent.ACTION_MOVE, 500f, 560f, 1316L, MotionEvent.CLASSIFICATION_TWO_FINGER_SWIPE));
        game.handleMotionEvent(mockView, mockSwipeEvent(
                MotionEvent.ACTION_MOVE, 500f, 620f, 1332L, MotionEvent.CLASSIFICATION_TWO_FINGER_SWIPE));
        game.handleMotionEvent(mockView, mockSwipeEvent(
                MotionEvent.ACTION_UP, 500f, 620f, 1348L, MotionEvent.CLASSIFICATION_TWO_FINGER_SWIPE));

        ArgumentCaptor<Short> scrollCaptor = ArgumentCaptor.forClass(Short.class);
        verify(mockConn, atLeastOnce()).sendMouseHighResScroll(scrollCaptor.capture());

        List<Short> scrolls = scrollCaptor.getAllValues();
        for (short delta : scrolls) {
            assertTrue("Expected only positive scroll deltas across consecutive swipes, but got: " + scrolls, delta > 0);
        }
    }

    @Test
    public void twoFingerSwipeCancel_resetsSwipeStateAndDoesNotScrollBackwards() throws Exception {
        game.handleMotionEvent(mockView, mockSwipeEvent(
                MotionEvent.ACTION_DOWN, 500f, 500f, 1000L, MotionEvent.CLASSIFICATION_TWO_FINGER_SWIPE));
        game.handleMotionEvent(mockView, mockSwipeEvent(
                MotionEvent.ACTION_MOVE, 500f, 560f, 1016L, MotionEvent.CLASSIFICATION_TWO_FINGER_SWIPE));
        game.handleMotionEvent(mockView, mockSwipeEvent(
                MotionEvent.ACTION_CANCEL, 500f, 500f, 1032L, MotionEvent.CLASSIFICATION_TWO_FINGER_SWIPE));

        ArgumentCaptor<Short> scrollCaptor = ArgumentCaptor.forClass(Short.class);
        verify(mockConn, atLeastOnce()).sendMouseHighResScroll(scrollCaptor.capture());

        List<Short> scrolls = scrollCaptor.getAllValues();
        for (short delta : scrolls) {
            assertTrue("Expected only positive scroll deltas before cancel, but got: " + scrolls, delta > 0);
        }
        assertFalse("pointerSwiping should be reset after ACTION_CANCEL", (boolean) getField(game, "pointerSwiping"));
    }

    @Test
    public void twoFingerSwipe_withSwapAxisEnabled_doesNotJumpOnFirstMove() throws Exception {
        prefConfig.trackpadSwapAxis = true;
        initTrackpadContexts(true);

        game.handleMotionEvent(mockView, mockSwipeEvent(
                MotionEvent.ACTION_DOWN, 100f, 500f, 1000L, MotionEvent.CLASSIFICATION_TWO_FINGER_SWIPE));
        game.handleMotionEvent(mockView, mockSwipeEvent(
                MotionEvent.ACTION_MOVE, 100f, 560f, 1016L, MotionEvent.CLASSIFICATION_TWO_FINGER_SWIPE));
        game.handleMotionEvent(mockView, mockSwipeEvent(
                MotionEvent.ACTION_UP, 100f, 500f, 1032L, MotionEvent.CLASSIFICATION_TWO_FINGER_SWIPE));

        ArgumentCaptor<Short> scrollCaptor = ArgumentCaptor.forClass(Short.class);
        verify(mockConn, atLeastOnce()).sendMouseHighResScroll(scrollCaptor.capture());
        verify(mockConn, never()).sendMouseHighResHScroll(anyShort());

        List<Short> scrolls = scrollCaptor.getAllValues();
        for (short delta : scrolls) {
            assertTrue("Expected only positive vertical scroll deltas, but got: " + scrolls, delta > 0);
        }
    }

    @Test
    public void twoFingerSwipe_doesNotTriggerSpuriousClickWhenActionDownHadNoneClassification() throws Exception {
        game.handleMotionEvent(mockView, mockSwipeEvent(
                MotionEvent.ACTION_DOWN, 500f, 500f, 1000L, MotionEvent.CLASSIFICATION_NONE));
        game.handleMotionEvent(mockView, mockSwipeEvent(
                MotionEvent.ACTION_MOVE, 500f, 560f, 1016L, MotionEvent.CLASSIFICATION_TWO_FINGER_SWIPE));
        game.handleMotionEvent(mockView, mockSwipeEvent(
                MotionEvent.ACTION_MOVE, 500f, 620f, 1032L, MotionEvent.CLASSIFICATION_TWO_FINGER_SWIPE));
        game.handleMotionEvent(mockView, mockSwipeEvent(
                MotionEvent.ACTION_UP, 500f, 620f, 1048L, MotionEvent.CLASSIFICATION_TWO_FINGER_SWIPE));

        verify(mockConn, never()).sendMouseButtonDown(anyByte());
        verify(mockConn, never()).sendMouseButtonUp(anyByte());
        assertFalse("pointerSwiping should be reset after ACTION_UP", (boolean) getField(game, "pointerSwiping"));
    }

    @Test
    public void hoverEventsWithTwoFingerSwipeClassification_doNotStartSwipeOrCauseReverseScroll() throws Exception {
        // Reproduces Samsung/Android sequence where ACTION_HOVER_EXIT and ACTION_HOVER_ENTER
        // carry CLASSIFICATION_TWO_FINGER_SWIPE around a cancelled or completed swipe.
        game.handleMotionEvent(mockView, mockSwipeEvent(
                MotionEvent.ACTION_HOVER_EXIT, 246f, 617f, 1000L, MotionEvent.CLASSIFICATION_TWO_FINGER_SWIPE));
        assertFalse("ACTION_HOVER_EXIT must not start pointerSwiping", (boolean) getField(game, "pointerSwiping"));

        game.handleMotionEvent(mockView, mockSwipeEvent(
                MotionEvent.ACTION_DOWN, 246f, 676f, 1001L, MotionEvent.CLASSIFICATION_TWO_FINGER_SWIPE));
        game.handleMotionEvent(mockView, mockSwipeEvent(
                MotionEvent.ACTION_CANCEL, 246f, 676f, 1003L, MotionEvent.CLASSIFICATION_TWO_FINGER_SWIPE));
        assertFalse("pointerSwiping should be reset after ACTION_CANCEL", (boolean) getField(game, "pointerSwiping"));

        game.handleMotionEvent(mockView, mockSwipeEvent(
                MotionEvent.ACTION_HOVER_ENTER, 246f, 617f, 1004L, MotionEvent.CLASSIFICATION_TWO_FINGER_SWIPE));
        assertFalse("ACTION_HOVER_ENTER must not re-enable pointerSwiping", (boolean) getField(game, "pointerSwiping"));

        // Subsequent upward scroll (negative Y deltas) should only emit negative scroll deltas
        game.handleMotionEvent(mockView, mockSwipeEvent(
                MotionEvent.ACTION_HOVER_EXIT, 246f, 617f, 1130L, MotionEvent.CLASSIFICATION_NONE));
        game.handleMotionEvent(mockView, mockSwipeEvent(
                MotionEvent.ACTION_DOWN, 246f, 676f, 1131L, MotionEvent.CLASSIFICATION_TWO_FINGER_SWIPE));
        game.handleMotionEvent(mockView, mockSwipeEvent(
                MotionEvent.ACTION_MOVE, 246f, 636f, 1147L, MotionEvent.CLASSIFICATION_TWO_FINGER_SWIPE));
        game.handleMotionEvent(mockView, mockSwipeEvent(
                MotionEvent.ACTION_MOVE, 246f, 596f, 1163L, MotionEvent.CLASSIFICATION_TWO_FINGER_SWIPE));
        game.handleMotionEvent(mockView, mockSwipeEvent(
                MotionEvent.ACTION_UP, 246f, 596f, 1179L, MotionEvent.CLASSIFICATION_TWO_FINGER_SWIPE));

        ArgumentCaptor<Short> scrollCaptor = ArgumentCaptor.forClass(Short.class);
        verify(mockConn, atLeastOnce()).sendMouseHighResScroll(scrollCaptor.capture());

        List<Short> scrolls = scrollCaptor.getAllValues();
        for (short delta : scrolls) {
            assertTrue("Expected only negative scroll deltas, but got: " + scrolls, delta < 0);
        }
        assertFalse("pointerSwiping should be false after swipe ends", (boolean) getField(game, "pointerSwiping"));
    }
}
