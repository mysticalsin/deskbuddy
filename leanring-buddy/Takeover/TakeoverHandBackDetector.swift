//
//  TakeoverHandBackDetector.swift
//  leanring-buddy
//
//  Pure. Decides when the user has physically taken the mouse back while
//  Deskbuddy drives. Our own posted events carry a marker and never reach
//  this detector (EscapeInterruptMonitor filters them). For the user's
//  events: a click always hands back; a move hands back once the pointer is
//  more than a few points from where the agent last put it, so a nudged desk
//  or trackpad jitter does not end the session.
//
//  Right after the agent jumps the cursor, a user move that was queued before
//  the jump can still arrive carrying the old position. Moves inside a short
//  grace window after an agent move are therefore ignored (clicks are not).
//

import CoreGraphics
import Foundation

nonisolated enum TakeoverUserMouseEventKind: Equatable, Sendable {
    case move
    case click
}

nonisolated struct TakeoverHandBackDetector: Sendable {
    /// "More than a few points" from the agent's last cursor position.
    static let defaultHandBackDistanceInPoints: CGFloat = 12
    static let defaultGraceIntervalAfterAgentMove: TimeInterval = 0.15

    let handBackDistanceInPoints: CGFloat
    let graceIntervalAfterAgentMove: TimeInterval
    /// Where the agent last put the cursor (CGEvent global coordinates), or
    /// where it was when the session started.
    private(set) var referenceCursorPosition: CGPoint?
    private(set) var lastAgentMoveTimestamp: TimeInterval?

    init(
        handBackDistanceInPoints: CGFloat = TakeoverHandBackDetector.defaultHandBackDistanceInPoints,
        graceIntervalAfterAgentMove: TimeInterval = TakeoverHandBackDetector.defaultGraceIntervalAfterAgentMove
    ) {
        self.handBackDistanceInPoints = handBackDistanceInPoints
        self.graceIntervalAfterAgentMove = graceIntervalAfterAgentMove
    }

    mutating func resetReference(to cursorPosition: CGPoint) {
        referenceCursorPosition = cursorPosition
        lastAgentMoveTimestamp = nil
    }

    /// Call before posting each agent mouse event. Timestamps are seconds on
    /// one monotonic clock (the session uses ProcessInfo.systemUptime).
    mutating func agentMovedCursor(to cursorPosition: CGPoint, timestamp: TimeInterval) {
        referenceCursorPosition = cursorPosition
        lastAgentMoveTimestamp = timestamp
    }

    /// True when this user event means "I'm taking over".
    func isHandBack(userMouseEventKind: TakeoverUserMouseEventKind, at userCursorPosition: CGPoint, timestamp: TimeInterval) -> Bool {
        if userMouseEventKind == .click { return true }
        guard let referenceCursorPosition else { return false }
        if let lastAgentMoveTimestamp, timestamp - lastAgentMoveTimestamp < graceIntervalAfterAgentMove {
            return false
        }
        let distanceFromReference = hypot(
            userCursorPosition.x - referenceCursorPosition.x,
            userCursorPosition.y - referenceCursorPosition.y
        )
        return distanceFromReference > handBackDistanceInPoints
    }
}
