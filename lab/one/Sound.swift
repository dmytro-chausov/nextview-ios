import AVFoundation

/// The sound of the iPhone, shared by the film (mpv, in this app) and the voices of a room (the page, WebKit).
/// mpv asks for the sound for itself alone and gives it back whenever one of its players stops: that would silence the
/// microphone and the friends. While a room talks the film only joins in; its requests are answered accordingly.
enum Sound {
    private static let lock = NSLock()
    private static var holdUntil = Date.distantPast
    private static var voice = false, mic = false, hooked = false

    typealias Active = @convention(c) (AnyObject, Selector, ObjCBool, UInt, UnsafeMutableRawPointer?) -> ObjCBool
    typealias Whole = @convention(c) (AnyObject, Selector, NSString, NSString, UInt, UInt, UnsafeMutableRawPointer?) -> ObjCBool
    typealias Plain = @convention(c) (AnyObject, Selector, NSString, UnsafeMutableRawPointer?) -> ObjCBool
    typealias Options = @convention(c) (AnyObject, Selector, NSString, UInt, UnsafeMutableRawPointer?) -> ObjCBool
    private static let wholeSel = NSSelectorFromString("setCategory:mode:routeSharingPolicy:options:error:")
    private static var whole: Whole?

    private static func state() -> (voice: Bool, mic: Bool, hold: Bool) {
        lock.lock(); defer { lock.unlock() }
        return (voice || mic, mic, Date() < holdUntil)
    }

    /// What the app asks of iOS while a room talks: with a microphone also recording; aloud, not into the earpiece.
    private static func together(_ me: AnyObject, _ mic: Bool, _ err: UnsafeMutableRawPointer?) -> ObjCBool {
        guard let f = whole else { return false }
        let o: AVAudioSession.CategoryOptions = mic ? [.mixWithOthers, .defaultToSpeaker, .allowBluetoothA2DP] : [.mixWithOthers]
        let c: AVAudioSession.Category = mic ? .playAndRecord : .playback
        return f(me, wholeSel, c.rawValue as NSString, AVAudioSession.Mode.default.rawValue as NSString, 0, o.rawValue, err)
    }

    /// Once, before the first film.
    static func hook() {
        if hooked { return }
        hooked = true
        let cls: AnyClass = AVAudioSession.self
        let activeSel = NSSelectorFromString("setActive:withOptions:error:")
        if let m = class_getInstanceMethod(cls, activeSel) {
            let orig = unsafeBitCast(method_getImplementation(m), to: Active.self)
            let b: @convention(block) (AnyObject, ObjCBool, UInt, UnsafeMutableRawPointer?) -> ObjCBool = { me, on, options, err in
                if !on.boolValue { let s = state(); if s.voice || s.hold { return true } }
                return orig(me, activeSel, on, options, err)
            }
            method_setImplementation(m, imp_implementationWithBlock(b))
        }
        if let m = class_getInstanceMethod(cls, wholeSel) {
            let orig = unsafeBitCast(method_getImplementation(m), to: Whole.self)
            whole = orig
            let b: @convention(block) (AnyObject, NSString, NSString, UInt, UInt, UnsafeMutableRawPointer?) -> ObjCBool = { me, c, mode, policy, options, err in
                let s = state()
                return s.voice ? together(me, s.mic, err) : orig(me, wholeSel, c, mode, policy, options, err)
            }
            method_setImplementation(m, imp_implementationWithBlock(b))
        }
        // The two ways of mpv: without them the start of a film would take the microphone away from a talk.
        let optSel = NSSelectorFromString("setCategory:withOptions:error:")
        if let m = class_getInstanceMethod(cls, optSel) {
            let orig = unsafeBitCast(method_getImplementation(m), to: Options.self)
            let b: @convention(block) (AnyObject, NSString, UInt, UnsafeMutableRawPointer?) -> ObjCBool = { me, c, options, err in
                let s = state()
                return s.voice && whole != nil ? together(me, s.mic, err) : orig(me, optSel, c, options, err)
            }
            method_setImplementation(m, imp_implementationWithBlock(b))
        }
        let modeSel = NSSelectorFromString("setMode:error:")
        if let m = class_getInstanceMethod(cls, modeSel) {
            let orig = unsafeBitCast(method_getImplementation(m), to: Plain.self)
            let b: @convention(block) (AnyObject, NSString, UnsafeMutableRawPointer?) -> ObjCBool = { me, mode, err in
                state().voice ? true : orig(me, modeSel, mode, err)
            }
            method_setImplementation(m, imp_implementationWithBlock(b))
        }
        let plainSel = NSSelectorFromString("setCategory:error:")
        if let m = class_getInstanceMethod(cls, plainSel) {
            let orig = unsafeBitCast(method_getImplementation(m), to: Plain.self)
            let b: @convention(block) (AnyObject, NSString, UnsafeMutableRawPointer?) -> ObjCBool = { me, c, err in
                let s = state()
                return s.voice && whole != nil ? together(me, s.mic, err) : orig(me, plainSel, c, err)
            }
            method_setImplementation(m, imp_implementationWithBlock(b))
        }
    }

    /// While two players of the app change places nobody may switch the sound off.
    static func keep(_ seconds: Double) {
        lock.lock(); holdUntil = max(holdUntil, Date().addingTimeInterval(seconds)); lock.unlock()
    }

    /// iOS' own player begins a film: unlike mpv it does not ask for the sound itself.
    static func film() {
        keep(4) // (an mpv that is just going must not switch it off)
        let s = AVAudioSession.sharedInstance()
        try? s.setCategory(.playback, mode: .moviePlayback, policy: .default, options: [])
        try? s.setActive(true)
    }

    /// AirPlay is left: a session that may record and does not allow AirPlay takes the sound back to the phone, then it is given up.
    /// Only where the microphone was allowed before: nobody shall be asked for it because of this. `free`: still no film?
    static func letGo(_ free: @escaping () -> Bool) {
        let st = state()
        if st.voice || st.mic || st.hold { return }
        let s = AVAudioSession.sharedInstance()
        let mic = s.recordPermission == .granted
        if mic {
            try? s.setCategory(.playAndRecord, mode: .default, options: [.defaultToSpeaker])
            try? s.setActive(true)
            try? s.overrideOutputAudioPort(.speaker)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + (mic ? 0.8 : 0)) {
            let now = state()
            if now.voice || now.mic { return }
            if free() { try? s.setActive(false, options: .notifyOthersOnDeactivation) }
            try? s.setCategory(.playback, mode: .moviePlayback, policy: .default, options: [])
            if !free() { try? s.setActive(true) }
        }
    }

    /// The page: a talk with others is open / the microphone is on. nil = as it was.
    static func room(voice v: Bool? = nil, mic m: Bool? = nil) {
        lock.lock()
        let before = (voice || mic, mic)
        if let v = v { voice = v }
        if let m = m { mic = m }
        let after = (voice || mic, mic)
        lock.unlock()
        if before == after { return }
        let s = AVAudioSession.sharedInstance()
        // (with a talk open the hook turns this into "join in")
        try? s.setCategory(.playback, mode: .moviePlayback, policy: .default, options: [])
        try? s.setActive(true)
    }
}
