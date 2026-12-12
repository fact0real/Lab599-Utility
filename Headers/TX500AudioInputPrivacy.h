#import <Cocoa/Cocoa.h>
#import <CoreAudio/CoreAudio.h>

// Only called for an explicitly selected, enumerated input, before opening an audio queue.
// Built-in inputs hear the room. Permission is per start, never persisted or inferred from macOS consent.
static inline BOOL TX500ConfirmSelectedInput(NSString *uid, NSError **error) {
    CFStringRef uidRef=(__bridge CFStringRef)uid;
    AudioValueTranslation translation={&uidRef,sizeof(uidRef),NULL,0};
    AudioDeviceID device=kAudioObjectUnknown;
    translation.mOutputData=&device; translation.mOutputDataSize=sizeof(device);
    AudioObjectPropertyAddress address={kAudioHardwarePropertyDeviceForUID,kAudioObjectPropertyScopeGlobal,kAudioObjectPropertyElementMain};
    UInt32 size=sizeof(translation);
    if(AudioObjectGetPropertyData(kAudioObjectSystemObject,&address,0,NULL,&size,&translation)!=noErr || device==kAudioObjectUnknown) {
        if(error) *error=[NSError errorWithDomain:@"TX500AudioErrorDomain" code:2 userInfo:@{NSLocalizedDescriptionKey:@"The selected receive input is unavailable. Choose a connected input in Station Profiles."}];
        return NO;
    }
    UInt32 transport=0; size=sizeof(transport);
    address.mSelector=kAudioDevicePropertyTransportType;
    if(AudioObjectGetPropertyData(device,&address,0,NULL,&size,&transport)!=noErr) {
        if(error) *error=[NSError errorWithDomain:@"TX500AudioErrorDomain" code:3 userInfo:@{NSLocalizedDescriptionKey:@"The selected input could not be identified. Choose the radio input in Station Profiles."}];
        return NO;
    }
    if(transport!=kAudioDeviceTransportTypeBuiltIn) return YES;
    BOOL accepted=NO;
    if(NSThread.isMainThread && !NSProcessInfo.processInfo.environment[@"TX500_TEST_MODE"].boolValue) {
        NSAlert *alert=[NSAlert new];
        alert.messageText=@"Open the Mac's own microphone?";
        alert.informativeText=@"This built-in input hears the room, not the radio. Listening or recording will capture that sound. Use the radio's input for radio reception.";
        [alert addButtonWithTitle:@"Cancel"];
        [alert addButtonWithTitle:@"Open the Mac's microphone"];
        accepted=[alert runModal]==NSAlertSecondButtonReturn;
    }
    if(!accepted && error) *error=[NSError errorWithDomain:@"TX500AudioErrorDomain" code:4 userInfo:@{NSLocalizedDescriptionKey:@"The Mac's microphone was not opened. Choose the radio's input, or confirm opening the built-in input from the listening screen."}];
    return accepted;
}

// macOS files every audio input, the radio's USB interface included, under the
// Microphone privacy permission. Without it an audio queue either fails to
// start or runs and delivers silence, so the permission is checked and, when
// undecided, requested before any input is opened.
//
// AVCaptureDevice is looked up at run time so that test binaries which do not
// link AVFoundation still build and run; they never reach a real input.
@interface NSObject (TX500CaptureAuthorization)
+ (NSInteger)authorizationStatusForMediaType:(NSString *)mediaType;
+ (void)requestAccessForMediaType:(NSString *)mediaType completionHandler:(void (^)(BOOL granted))handler;
@end

static inline BOOL TX500EnsureMicrophoneAccess(NSError **error) {
    if(NSProcessInfo.processInfo.environment[@"TX500_TEST_MODE"].boolValue) return YES;
    Class capture=NSClassFromString(@"AVCaptureDevice");
    if(!capture || ![capture respondsToSelector:@selector(authorizationStatusForMediaType:)]) return YES;
    NSString *audio=@"soun"; // AVMediaTypeAudio
    NSInteger status=[capture authorizationStatusForMediaType:audio];
    if(status==3) return YES; // AVAuthorizationStatusAuthorized
    if(status==0) { // AVAuthorizationStatusNotDetermined
        [capture requestAccessForMediaType:audio completionHandler:^(BOOL granted) { (void)granted; }];
        if(error) *error=[NSError errorWithDomain:@"TX500AudioErrorDomain" code:5 userInfo:@{NSLocalizedDescriptionKey:@"macOS is asking whether Lab599 Utility may use the microphone, which is how it classifies the radio's audio input. Click Allow, then start again."}];
        return NO;
    }
    if(error) *error=[NSError errorWithDomain:@"TX500AudioErrorDomain" code:6 userInfo:@{NSLocalizedDescriptionKey:@"Microphone access is off for Lab599 Utility, so macOS will not deliver the radio's receive audio. Turn it on in System Settings \u2192 Privacy & Security \u2192 Microphone, then quit and reopen the app."}];
    return NO;
}

// For a start the user asked for: when macOS has not decided yet, show its
// prompt and report the answer on the main queue, so the caller can carry on
// with the start itself instead of making the user press the button again.
// Returns YES when a prompt was requested (the caller should wait for the
// completion), NO when there is nothing to ask and the caller should proceed.
static inline BOOL TX500RequestMicrophoneAccessIfUndecided(void (^completion)(BOOL granted)) {
    if(NSProcessInfo.processInfo.environment[@"TX500_TEST_MODE"].boolValue) return NO;
    Class capture=NSClassFromString(@"AVCaptureDevice");
    if(!capture || ![capture respondsToSelector:@selector(authorizationStatusForMediaType:)]) return NO;
    NSString *audio=@"soun"; // AVMediaTypeAudio
    if([capture authorizationStatusForMediaType:audio]!=0) return NO; // already decided
    [capture requestAccessForMediaType:audio completionHandler:^(BOOL granted) {
        dispatch_async(dispatch_get_main_queue(), ^{ if(completion) completion(granted); });
    }];
    return YES;
}

// Renders an OSStatus as its number plus its four-character code when it has one.
static inline NSString *TX500AudioStatusDescription(OSStatus status) {
    char c[5]={(char)((status>>24)&0xFF),(char)((status>>16)&0xFF),(char)((status>>8)&0xFF),(char)(status&0xFF),0};
    for(int i=0;i<4;i++) if(c[i]<0x20 || c[i]>0x7E) return [NSString stringWithFormat:@"%d",(int)status];
    return [NSString stringWithFormat:@"%d '%s'",(int)status,c];
}
