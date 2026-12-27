package com.github.barteksc.pdfviewer;

import static org.mockito.ArgumentMatchers.*;
import static org.mockito.Mockito.*;

import com.facebook.react.bridge.JavaOnlyMap;
import com.facebook.react.uimanager.events.RCTModernEventEmitter;
import org.junit.Test;
import org.junit.runner.RunWith;
import org.robolectric.RobolectricTestRunner;
import org.wonday.pdf.events.TopChangeEvent;

@RunWith(RobolectricTestRunner.class)
@org.robolectric.annotation.Config(sdk = 28)
public class TopChangeEventTest {
    @Test
    public void messagesAreSentAsEventsThatCannotReplaceEachOther() {
        RCTModernEventEmitter emitter = mock(RCTModernEventEmitter.class);
        JavaOnlyMap loadComplete = JavaOnlyMap.of("message", "loadComplete|5|396|619|[]");

        new TopChangeEvent(1, 2, loadComplete).dispatchModern(emitter);

        verify(emitter).receiveEvent(eq(1), eq(2), eq("topChange"), eq(false), anyInt(), same(loadComplete), anyInt());
    }
}
