#import "SBHotKey.h"
#import <Carbon/Carbon.h>

static const OSType kSBHotKeySignature = 'SPLB';

typedef struct {
    SBHotKeyAction action;
    UInt32         keyCode;
    UInt32         modifiers;
} SBHotKeyBinding;

static const SBHotKeyBinding kSBDefaultBindings[] = {
    { SBHotKeyTogglePopover, kVK_Space,       controlKey | optionKey },
    { SBHotKeySplit2,        kVK_ANSI_2,      controlKey | optionKey },
    { SBHotKeySplit3,        kVK_ANSI_3,      controlKey | optionKey },
    { SBHotKeySplit4,        kVK_ANSI_4,      controlKey | optionKey },
    { SBHotKeyNudgeLeft,     kVK_LeftArrow,   controlKey | optionKey },
    { SBHotKeyNudgeRight,    kVK_RightArrow,  controlKey | optionKey },
    { SBHotKeyNudgeUp,       kVK_UpArrow,     controlKey | optionKey },
    { SBHotKeyNudgeDown,     kVK_DownArrow,   controlKey | optionKey },
    { SBHotKeyEqualize,      kVK_ANSI_Equal,  controlKey | optionKey },
    { SBHotKeySwap,          kVK_ANSI_S,      controlKey | optionKey },
    { SBHotKeyUndo,          kVK_ANSI_Z,      controlKey | optionKey },
    { SBHotKeyRelease,       kVK_Delete,      controlKey | optionKey }
};

enum { kSBBindingCount = (int)(sizeof(kSBDefaultBindings) / sizeof(kSBDefaultBindings[0])) };

static OSStatus sb_hotkey_handler(EventHandlerCallRef nextHandler,
                                  EventRef event,
                                  void *userData) {
    (void)nextHandler;
    if (!userData || !event) return noErr;

    EventHotKeyID hkID;
    OSStatus err = GetEventParameter(event,
                                     kEventParamDirectObject,
                                     typeEventHotKeyID,
                                     NULL,
                                     sizeof(hkID),
                                     NULL,
                                     &hkID);
    if (err == noErr && hkID.signature == kSBHotKeySignature) {
        SBHotKey *hk = (__bridge SBHotKey *)userData;
        if (hk.onAction) {
            hk.onAction((SBHotKeyAction)hkID.id);
        }
    }
    return noErr;
}

@implementation SBHotKey {
    EventHotKeyRef  _refs[kSBBindingCount];
    EventHandlerRef _handlerRef;
    BOOL            _registeredAny;
}

- (BOOL)isRegistered {
    return _registeredAny;
}

- (BOOL)registerAllHotKeys {
    [self unregisterAll];

    EventTypeSpec spec;
    spec.eventClass = kEventClassKeyboard;
    spec.eventKind  = kEventHotKeyPressed;

    OSStatus err = InstallApplicationEventHandler(&sb_hotkey_handler,
                                                  1,
                                                  &spec,
                                                  (__bridge void *)self,
                                                  &_handlerRef);
    if (err != noErr) {
        _handlerRef = NULL;
        return NO;
    }

    int okCount = 0;
    for (int i = 0; i < kSBBindingCount; i++) {
        EventHotKeyID hkID;
        hkID.signature = kSBHotKeySignature;
        hkID.id        = (UInt32)kSBDefaultBindings[i].action;

        EventHotKeyRef ref = NULL;
        OSStatus r = RegisterEventHotKey(kSBDefaultBindings[i].keyCode,
                                         kSBDefaultBindings[i].modifiers,
                                         hkID,
                                         GetApplicationEventTarget(),
                                         0,
                                         &ref);
        if (r == noErr && ref != NULL) {
            _refs[i] = ref;
            okCount++;
        } else {
            _refs[i] = NULL;
        }
    }

    _registeredAny = (okCount > 0);
    if (!_registeredAny && _handlerRef) {
        RemoveEventHandler(_handlerRef);
        _handlerRef = NULL;
    }
    return _registeredAny;
}

- (void)unregisterAll {
    for (int i = 0; i < kSBBindingCount; i++) {
        if (_refs[i]) {
            UnregisterEventHotKey(_refs[i]);
            _refs[i] = NULL;
        }
    }
    if (_handlerRef) {
        RemoveEventHandler(_handlerRef);
        _handlerRef = NULL;
    }
    _registeredAny = NO;
}

- (void)dealloc {
    [self unregisterAll];
}

@end
