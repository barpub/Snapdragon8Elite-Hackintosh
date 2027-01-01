//
//  WaveSpring.swift
//  Adapted from jtrivedi/Wave (https://github.com/jtrivedi/Wave)
//
//  Copyright (c) 2022 Janum Trivedi.
//
//  Permission is hereby granted, free of charge, to any person obtaining a copy
//  of this software and associated documentation files (the "Software"), to deal
//  in the Software without restriction, including without limitation the rights
//  to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
//  copies of the Software, and to permit persons to whom the Software is
//  furnished to do so, subject to the following conditions:
//
//  The above copyright notice and this permission notice shall be included in all
//  copies or substantial portions of the Software.
//

import CoreGraphics
import Foundation

/// Exact analytical spring specification from jtrivedi/Wave.
struct WaveSpring {
    let dampingRatio: CGFloat
    let response: CGFloat
    let stiffness: CGFloat
    let mass: CGFloat
    let angularFrequency: CGFloat
    let settlingDuration: TimeInterval

    private static let defaultSettlingPercentage: CGFloat = 0.0005

    init(dampingRatio: CGFloat, response: CGFloat, mass: CGFloat = 1.0) {
        precondition(dampingRatio >= 0)
        precondition(response >= 0)
        precondition(mass > 0)

        self.dampingRatio = dampingRatio
        self.mass = mass
        self.angularFrequency = response == 0 ? .infinity : (2 * .pi / response)
        self.response = angularFrequency.isInfinite ? 0 : response
        self.stiffness = response == 0 ? .infinity : angularFrequency * angularFrequency * mass
        self.settlingDuration = Self.settlingTime(dampingRatio: dampingRatio, angularFrequency: angularFrequency)
    }

    init(dampingRatio: CGFloat, stiffness: CGFloat, mass: CGFloat = 1.0) {
        precondition(stiffness > 0)
        precondition(dampingRatio >= 0)
        precondition(mass > 0)

        self.dampingRatio = dampingRatio
        self.stiffness = stiffness
        self.mass = mass
        self.angularFrequency = sqrt(stiffness / mass)
        self.response = 2 * .pi / angularFrequency
        self.settlingDuration = Self.settlingTime(dampingRatio: dampingRatio, angularFrequency: angularFrequency)
    }

    static func overdampedRoot(_ ratio: CGFloat) -> CGFloat {
        sqrt(ratio - 1) * sqrt(ratio + 1)
    }

    private static func settlingTime(dampingRatio: CGFloat, angularFrequency: CGFloat) -> TimeInterval {
        if angularFrequency.isInfinite { return 0 }
        if dampingRatio == 0 { return .infinity }

        let decayTime = -log(defaultSettlingPercentage) / angularFrequency
        let criticalDuration = 1.25 * decayTime

        if dampingRatio < 1 {
            let firstPeak = .pi / (angularFrequency * sqrt(1 - dampingRatio * dampingRatio))
            return TimeInterval(max(decayTime / dampingRatio, min(firstPeak, criticalDuration)))
        }
        return TimeInterval(criticalDuration * (dampingRatio + overdampedRoot(dampingRatio)))
    }
}

/// Closed-form damped harmonic oscillator step from jtrivedi/Wave.
struct WaveSpringStep {
    private let positionScale: CGFloat
    private let positionFromVelocity: CGFloat
    private let velocityScale: CGFloat
    private let velocityFromPosition: CGFloat

    init(_ spring: WaveSpring, dt: TimeInterval) {
        if spring.response == 0 {
            positionScale = 0
            positionFromVelocity = 0
            velocityScale = 0
            velocityFromPosition = 0
            return
        }

        let omega = spring.angularFrequency
        let time = omega * CGFloat(min(dt, 0.25))

        if time == 0 {
            positionScale = 1
            positionFromVelocity = CGFloat(dt)
            velocityScale = 1
            velocityFromPosition = 0
            return
        }

        let ratio = spring.dampingRatio
        let impulse: CGFloat
        if ratio < 1 {
            let frequency = sqrt(1 - ratio * ratio)
            let decay = exp(-ratio * time)
            let cosine = decay * cos(frequency * time)
            impulse = decay * sin(frequency * time) / frequency
            positionScale = cosine + ratio * impulse
            velocityScale = cosine - ratio * impulse
        } else if ratio == 1 {
            let decay = exp(-time)
            impulse = time * decay
            positionScale = decay + impulse
            velocityScale = decay - impulse
        } else {
            let root = WaveSpring.overdampedRoot(ratio)
            let slowRate = 1 / (ratio + root)
            let slow = exp(-time * slowRate)
            let difference = -slow * expm1(-2 * time * root)
            impulse = (difference / 2) / root
            positionScale = slow + slowRate * impulse
            velocityScale = (slow - difference) - slowRate * impulse
        }

        positionFromVelocity = impulse / omega
        velocityFromPosition = -omega * impulse
    }

    func advance(_ value: CGFloat, toward target: CGFloat, velocity: CGFloat) -> (value: CGFloat, velocity: CGFloat) {
        let displacement = value - target
        let position = positionScale > 0.5
            ? value + (positionScale - 1) * displacement
            : target + positionScale * displacement
        return (
            position + positionFromVelocity * velocity,
            velocityFromPosition * displacement + velocityScale * velocity
        )
    }
}

/// Retargetable scalar spring channel that preserves velocity across mid-flight interruptions.
struct ScalarSpringChannel {
    var value: CGFloat
    var velocity: CGFloat = 0
    var target: CGFloat
    var spring: WaveSpring
    var epsilon: CGFloat

    var isSettled: Bool {
        abs(value - target) <= epsilon && abs(velocity) <= epsilon * 12
    }

    mutating func snap(to newValue: CGFloat) {
        value = newValue
        target = newValue
        velocity = 0
    }

    mutating func retarget(to newTarget: CGFloat, spring newSpring: WaveSpring? = nil, velocityImpulse: CGFloat = 0) {
        target = newTarget
        if let s = newSpring {
            spring = s
        }
        velocity += velocityImpulse
    }

    mutating func step(dt: TimeInterval) {
        guard !isSettled else {
            value = target
            velocity = 0
            return
        }
        let next = WaveSpringStep(spring, dt: dt).advance(value, toward: target, velocity: velocity)
        value = next.value
        velocity = next.velocity
        if isSettled {
            value = target
            velocity = 0
        }
    }
}
