import CoreAudio

/// CoreAudio output controls; unsupported fixed-volume devices fail visibly.
enum SystemAudio {
    static func perform(_ action: String) throws {
        var device = AudioDeviceID(0), size = UInt32(MemoryLayout<AudioDeviceID>.size)
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultOutputDevice, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &device) == noErr, device != 0 else { throw IntegrationError.message("No default audio output is available.") }
        func outputAddress(_ selector: AudioObjectPropertySelector, _ channel: UInt32) -> AudioObjectPropertyAddress {
            AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioDevicePropertyScopeOutput, mElement: channel)
        }
        func writable(_ selector: AudioObjectPropertySelector, _ channel: UInt32) -> Bool {
            var channelAddress = outputAddress(selector, channel), settable: DarwinBoolean = false
            return AudioObjectHasProperty(device, &channelAddress) && AudioObjectIsPropertySettable(device, &channelAddress, &settable) == noErr && settable.boolValue
        }
        // The main element, or both stereo channels together so the balance never shifts.
        func channels(_ selector: AudioObjectPropertySelector) -> [UInt32] {
            writable(selector, 0) ? [0] : (writable(selector, 1) && writable(selector, 2) ? [1, 2] : [])
        }
        if action == "mute" {
            let channels = channels(kAudioDevicePropertyMute)
            guard let first = channels.first else { throw IntegrationError.message("This output device does not expose mute control.") }
            var mute: UInt32 = 0, firstAddress = outputAddress(kAudioDevicePropertyMute, first)
            size = UInt32(MemoryLayout<UInt32>.size)
            guard AudioObjectGetPropertyData(device, &firstAddress, 0, nil, &size, &mute) == noErr else { throw IntegrationError.message("This output device does not expose mute control.") }
            mute = mute == 0 ? 1 : 0
            for channel in channels {
                var channelAddress = outputAddress(kAudioDevicePropertyMute, channel)
                guard AudioObjectSetPropertyData(device, &channelAddress, 0, nil, size, &mute) == noErr else { throw IntegrationError.message("The output device rejected mute control.") }
            }
            return
        }
        let volumeChannels = channels(kAudioDevicePropertyVolumeScalar)
        guard !volumeChannels.isEmpty else { throw IntegrationError.message("This output device has no writable volume control.") }
        // Like the volume-up key: raising the volume unmutes. Done first, so a rejected unmute
        // changes nothing; a device without mute is left alone.
        if action == "volumeUp" {
            var unmuted: UInt32 = 0
            for channel in channels(kAudioDevicePropertyMute) {
                var channelAddress = outputAddress(kAudioDevicePropertyMute, channel)
                guard AudioObjectSetPropertyData(device, &channelAddress, 0, nil, UInt32(MemoryLayout<UInt32>.size), &unmuted) == noErr else { throw IntegrationError.message("The output device rejected mute control.") }
            }
        }
        for channel in volumeChannels {
            var channelAddress = outputAddress(kAudioDevicePropertyVolumeScalar, channel), value: Float32 = 0
            size = UInt32(MemoryLayout<Float32>.size)
            guard AudioObjectGetPropertyData(device, &channelAddress, 0, nil, &size, &value) == noErr else { throw IntegrationError.message("The output device did not report its volume.") }
            value = min(1, max(0, value + (action == "volumeUp" ? 0.0625 : -0.0625)))
            guard AudioObjectSetPropertyData(device, &channelAddress, 0, nil, size, &value) == noErr else { throw IntegrationError.message("The output device rejected volume control.") }
        }
    }
}
