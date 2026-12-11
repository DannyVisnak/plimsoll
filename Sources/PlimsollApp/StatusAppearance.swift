import AppKit
import Foundation

extension AppModel {
    enum IconState {
        case standard, charging, noLimit, attention, unsupported
    }

    var deviceLine: String? {
        guard let status, let model = status.modelIdentifier, let version = status.macOSVersion else { return nil }
        if let build = status.macOSBuild { return "\(model), macOS \(version) (\(build))" }
        return "\(model), macOS \(version)"
    }

    var stateLine: String {
        if case .setting(let value) = operation { return "Setting \(value)%…" }
        switch writeNotice {
        case .checkRequired: return "Not sure the change went through"
        case .setFailed: return "Couldn’t set the limit"
        case .setConfirmed(let value): return "Limit set to \(value)%"
        case .restoreFailed: return "Couldn't restore."
        default: break
        }
        guard let status, status.isFresh(at: Date()) else { return "Waiting for battery data" }
        switch status.native?.state {
        case "unsupported": return "Status only on this Mac"
        case "unplugged": return "On battery"
        case "conflict":
            if let tool = status.conflictingApps.first { return "Another charge tool is running: \(tool)" }
        case "unavailable":
            if let value = status.native?.currentLimit, value != 100 { return "Limit is \(value)%" }
            if status.state == "unknown" { return "Charge limit not available on this Mac" }
        case "externalChange": return "Limit changed outside Plimsoll"
        default: break
        }
        return status.stateLine
    }

    var statusDetail: String? {
        if case .setting = operation { return "Checking with macOS…" }
        if operation != nil { return nil }
        switch writeNotice {
        case .checkRequired: return "Plimsoll won’t change anything until it has a fresh reading."
        case .setFailed(let requested, let reported):
            return reported.map { "Plimsoll asked for \(requested)%, macOS reports \($0)%. Nothing else was changed." }
        case .setConfirmed: return "macOS confirms it in two places."
        case .removeUnconfirmed:
            return "The limit couldn’t be confirmed, so nothing was removed. Set it in System Settings > Battery, then try again."
        case .restoreFailed:
            if let value = status?.native?.currentLimit {
                return "Couldn’t confirm the restore. macOS reports \(value)%. Set it yourself: System Settings > Battery > ⓘ next to Charging > Charge Limit."
            }
            return "Set it yourself: System Settings > Battery > ⓘ next to Charging > Charge Limit."
        case .restored(let value): return "Restored. macOS reports \(value)% in both places Plimsoll checks."
        default: break
        }
        guard let status, status.isFresh(at: Date()) else {
            return "Plimsoll won’t change anything until it has a fresh reading."
        }
        switch status.native?.state {
        case "unsupported":
            if let model = status.modelIdentifier, let version = status.macOSVersion {
                return "Changing the limit hasn’t been tested on \(model) with macOS \(version) yet."
            }
        case "externalChange":
            if let value = status.native?.currentLimit { return "It is now \(value)%. Plimsoll has stopped making changes." }
        case "conflict": return "Plimsoll has paused its changes so the two don’t fight. Quit one of them."
        case "unplugged":
            if let value = status.native?.currentLimit ?? status.limit {
                return "Your \(value)% limit applies when you plug in. Connect the charger to change it."
            }
            return "Connect the charger to continue."
        default: break
        }
        switch status.state {
        case "holdingAtLimit": return "Plugged in, not charging."
        case "onBattery": return status.limit.map { "Limit of \($0)% applies when you plug in." }
        case "chargingPastLimit", "aboveLimitNotCharging":
            return "Cause unknown. macOS sometimes charges to full to recalibrate its battery reading."
        case "chargingTowardLimit":
            if let percent = currentPercent, let watts = status.adapterWatts { return "Now \(percent). \(watts) W adapter." }
            return nil
        default: return status.detail
        }
    }

    var iconState: IconState {
        switch writeNotice {
        case .checkRequired, .setFailed, .restoreFailed, .removeUnconfirmed, .removeLoginFailed: return .attention
        default: break
        }
        switch status?.native?.state {
        case "unsupported": return .unsupported
        case "externalChange", "recoveryRequired", "conflict": return .attention
        default: break
        }
        guard status?.isFresh(at: Date()) == true else { return .standard }
        switch status?.state {
        case "chargingTowardLimit": return .charging
        case "chargingPastLimit", "aboveLimitNotCharging": return .attention
        case "noLimitSet": return .noLimit
        default: return .standard
        }
    }
}

@MainActor
func menuMark(_ state: AppModel.IconState) -> NSImage {
    let size = NSSize(width: 16, height: 16)
    let image = NSImage(size: size, flipped: false) { _ in
        NSColor.black.set()
        let ring = NSBezierPath(ovalIn: NSRect(x: 3, y: 3, width: 10, height: 10))
        ring.lineWidth = 1.5
        if state == .unsupported {
            let dash: [CGFloat] = [2, 1.5]
            ring.setLineDash(dash, count: dash.count, phase: 0)
        }
        ring.stroke()
        let line = NSBezierPath()
        line.lineWidth = 1.5
        line.move(to: NSPoint(x: 0.75, y: 8))
        line.line(to: NSPoint(x: 15.25, y: 8))
        line.stroke()
        switch state {
        case .attention:
            NSBezierPath(ovalIn: NSRect(x: 12.5, y: 12.5, width: 3, height: 3)).fill()
        case .charging:
            let bolt = NSBezierPath()
            bolt.move(to: NSPoint(x: 14.5, y: 6))
            bolt.line(to: NSPoint(x: 11, y: 2.5))
            bolt.line(to: NSPoint(x: 13, y: 2.5))
            bolt.line(to: NSPoint(x: 12, y: 0))
            bolt.line(to: NSPoint(x: 16, y: 3.5))
            bolt.line(to: NSPoint(x: 13.75, y: 3.5))
            bolt.close()
            bolt.fill()
        case .standard:
            NSBezierPath(ovalIn: NSRect(x: 6.5, y: 6.5, width: 3, height: 3)).fill()
        case .noLimit, .unsupported:
            break
        }
        return true
    }
    image.isTemplate = true
    return image
}
