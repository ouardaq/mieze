import CoreGraphics
import Foundation

/// The strip of screen the pet currently lives on.
struct World {
    var floorY: CGFloat      // where its paws rest
    var minX: CGFloat
    var maxX: CGFloat
    var topY: CGFloat
}

/// Decides what the pet does. It knows nothing about windows or drawing: feed it time and the
/// pointer position, then read back where the pet is and what pose it's in.
final class PetBrain {
    enum State: String, CaseIterable {
        case idle, walk, run, loaf, sleep, happy, held, fall, land, jump, stretch
    }

    private enum Tune {
        static let halfWidth: CGFloat = 34        // design units kept clear of the screen edges
        static let walkSpeed: CGFloat = 46        // design units per second
        static let runSpeed: CGFloat = 190
        static let walkStride: CGFloat = 30       // design units per step cycle
        static let runStride: CGFloat = 64
        static let gravity: CGFloat = 2600        // screen points per second²
        static let terminalSpeed: CGFloat = 3600
        static let hangAngle: CGFloat = 0.85      // how far the body swings down when held by the scruff
        static let tiredAfter: CGFloat = 90       // seconds awake before naps get likely
    }

    // MARK: Settings

    var scale: CGFloat = 1
    var followCursor = false
    /// Stands still and waits, because she has just asked you something.
    var isWaiting = false {
        didSet { if isWaiting && (state == .walk || state == .run) { enter(.idle) } }
    }
    /// The local time of day in hours (14.5 = 2:30 pm). Nil means "daytime" (used by previews and tests).
    var hour: CGFloat?

    /// How lively the pet is at this time of day, 0 (deep night) … 1 (morning).
    /// Bright-eyed in the morning, steady through the day, winding down in the evening, sleepy at night.
    var energy: CGFloat {
        guard let hour = hour else { return 0.8 }
        let curve: [(CGFloat, CGFloat)] = [(0, 0.15), (5.5, 0.15), (6.5, 1), (10, 1), (11.5, 0.8), (19, 0.8),
                                           (22, 0.35), (23, 0.2), (24, 0.15)]
        let h = hour.truncatingRemainder(dividingBy: 24)
        for i in 1..<curve.count where h <= curve[i].0 {
            let (h0, e0) = curve[i - 1], (h1, e1) = curve[i]
            return mix(e0, e1, (h - h0) / max(h1 - h0, 0.001))
        }
        return 0.15
    }

    // MARK: What the rest of the app reads

    private(set) var state: State = .fall
    private(set) var position: CGPoint            // between the paws, in screen coordinates
    private(set) var facing: CGFloat = 1
    private(set) var particles: [Particle] = []

    var isResting: Bool { state == .loaf || state == .sleep }
    var isNappingOnRequest: Bool { isResting && (deepSleep || napRequested) }
    var isAirborne: Bool { state == .held || state == .fall || state == .jump }

    // MARK: Internals

    private var dice: Dice
    private var world: World
    private var clock: CGFloat = 0
    private var stateTime: CGFloat = 0
    private var stateLength: CGFloat = .infinity
    private var velocity: CGVector = .zero
    private var targetX: CGFloat = 0
    private var chasing = false                   // the run target tracks the pointer
    private var cheerOnArrival = false
    private var napRequested = false
    private var deepSleep = false                 // asked to nap: sleep until woken
    private var gait: CGFloat = 0                 // step cycles walked so far
    private var awakeFor: CGFloat = 0
    private var crouch: CGFloat = 0
    private var tilt: CGFloat = 0                 // body swing, a damped spring
    private var tiltSpeed: CGFloat = 0
    private var squash: CGFloat = 0               // squash and stretch, another spring
    private var squashSpeed: CGFloat = 0
    private var look: CGVector = .zero
    private var blink: CGFloat = 0
    private var blinkStart: CGFloat = -10
    private var nextBlink: CGFloat = 2
    private var grabOffset: CGVector = .zero
    private var carrySpeed: CGVector = .zero
    private var thrown = false
    private var bounces = 0
    private var dizzy = false
    private var emitClock: CGFloat = 0
    private var behindFor: CGFloat = 0
    private var pointerStillFor: CGFloat = 0
    private var lastPointer: CGPoint
    private var jumpLaunched = false
    private var yawnAt: CGFloat = .infinity           // when (in state time) the next idle yawn starts
    private static let windup: CGFloat = 0.32       // seconds of wiggling before a jump

    init(start: CGPoint, world: World, seed: UInt64? = nil) {
        position = start
        lastPointer = start
        self.world = world
        dice = seed.map { Dice(seed: $0) } ?? Dice.fresh()
        facing = dice.chance(0.5) ? 1 : -1
    }

    // MARK: - Things the user can do

    /// Picked up with the mouse.
    func grab(at pointer: CGPoint) {
        grabOffset = CGVector(dx: pointer.x - position.x, dy: pointer.y - position.y)
        carrySpeed = .zero
        dizzy = false
        if state == .sleep { awakeFor = 0 }
        enter(.held)
    }

    /// Let go, possibly mid-swing.
    func release(velocity throwVelocity: CGVector) {
        guard state == .held else { return }
        let speed = hypot(throwVelocity.dx, throwVelocity.dy)
        let limit: CGFloat = 3200
        let factor = speed > limit ? limit / speed : 1
        velocity = CGVector(dx: throwVelocity.dx * factor, dy: throwVelocity.dy * factor)
        thrown = speed > 700
        bounces = 0
        enter(.fall)
    }

    /// Clicked.
    func pet() {
        guard !isAirborne else { return }
        if state == .sleep { awakeFor = 0 }
        dizzy = false
        enter(.happy)
    }

    /// Run over to a spot on the floor and be pleased about it.
    func comeHere(to x: CGFloat) {
        guard !isAirborne else { return }
        if state == .sleep { awakeFor = 0 }
        dizzy = false
        startMoving(.run, to: x)
        cheerOnArrival = true
    }

    /// Wander over to a spot without any fuss: walking when it's near, trotting when it's far.
    func strollOver(to x: CGFloat) {
        guard !isAirborne else { return }
        if isResting { awakeFor = 0 }
        dizzy = false
        startMoving(abs(x - position.x) > 260 * scale ? .run : .walk, to: x)
    }

    /// Curl up and sleep until woken.
    func nap() {
        guard !isAirborne, !isResting else { return }
        dizzy = false
        napRequested = true
        deepSleep = true
        enter(.loaf)
    }

    func wake() {
        guard isResting else { return }
        awakeFor = 0
        enter(.stretch)                           // a good stretch after every nap
    }

    /// Appear somewhere new and fall to the floor (used at launch and to hop between displays).
    func drop(at point: CGPoint) {
        position = point
        velocity = .zero
        thrown = false
        bounces = 0
        dizzy = false
        enter(.fall)
    }

    /// Is this screen point on the pet's body?
    func hitTest(_ point: CGPoint) -> Bool {
        let local = CGPoint(x: (point.x - position.x) / scale * facing, y: (point.y - position.y) / scale)
        return Rig(pose).contains(local)
    }

    // MARK: - Simulation

    func update(dt: CGFloat, pointer: CGPoint, world: World) {
        guard dt > 0 else { return }
        self.world = world
        clock += dt
        stateTime += dt
        if state != .sleep { awakeFor += dt }

        if hypot(pointer.x - lastPointer.x, pointer.y - lastPointer.y) > 3 {
            lastPointer = pointer
            pointerStillFor = 0
        } else {
            pointerStillFor += dt
        }

        switch state {
        case .idle: updateIdle(dt, pointer)
        case .stretch: updateStretch()
        case .walk, .run: updateMoving(dt, pointer)
        case .loaf: updateLoaf(pointer)
        case .sleep: updateSleep(dt, pointer)
        case .happy: updateHappy(dt)
        case .held: updateHeld(dt, pointer)
        case .fall: updateFall(dt)
        case .jump: updateJump(dt)
        case .land: updateLand()
        }

        updateSprings(dt)
        updateFace(dt, pointer)
        updateParticles(dt)
    }

    private func enter(_ next: State) {
        state = next
        stateTime = 0
        chasing = false
        cheerOnArrival = false
        emitClock = 0
        if next != .loaf && next != .sleep {
            napRequested = false
            deepSleep = false
        }
        switch next {
        case .idle:
            stateLength = dice.range(2, 6.5)
            behindFor = 0
            yawnAt = dice.chance((1 - energy) * 0.55) ? dice.range(0.3, 1.2) : .infinity    // sleepy cats yawn
        case .stretch:
            stateLength = 1.7
        case .loaf:
            stateLength = napRequested ? 1 : dice.range(6, 14)
        case .sleep:
            // Naps run much longer at night.
            stateLength = deepSleep ? .infinity : dice.range(35, 80) * (0.5 + (1 - energy) * 3.5)
            emitClock = 0.8
            napRequested = false
        case .happy:
            stateLength = 1.8
        case .land:
            stateLength = dizzy ? 2 : 0.35
        case .jump:
            stateLength = .infinity
            jumpLaunched = false
        case .walk, .run, .held, .fall:
            stateLength = .infinity
        }
    }

    private func startMoving(_ gaitState: State, to x: CGFloat) {
        enter(gaitState)
        targetX = clampX(x)
    }

    /// Keeps the pet on the floor and inside the screen. Returns false if the floor fell away.
    private func stayOnGround() -> Bool {
        if position.y > world.floorY + 3 {
            velocity = .zero
            thrown = false
            bounces = 0
            enter(.fall)
            return false
        }
        position.y = world.floorY
        position.x = clampX(position.x)
        return true
    }

    private var walkableRange: (low: CGFloat, high: CGFloat) {
        let margin = Tune.halfWidth * scale
        let low = world.minX + margin, high = world.maxX - margin
        if low < high { return (low, high) }
        let middle = (world.minX + world.maxX) / 2
        return (middle, middle)
    }

    private func clampX(_ x: CGFloat) -> CGFloat {
        let range = walkableRange
        return clamp(x, range.low, range.high)
    }

    private func wanderTarget(from minimum: CGFloat, to maximum: CGFloat) -> CGFloat {
        let range = walkableRange
        let roomLeft = position.x - range.low, roomRight = range.high - position.x
        var direction: CGFloat = dice.chance(0.5) ? 1 : -1
        // Don't pick a side with no room to walk.
        let needed = minimum * scale * 0.6
        if direction > 0 && roomRight < needed && roomLeft > roomRight { direction = -1 }
        if direction < 0 && roomLeft < needed && roomRight > roomLeft { direction = 1 }
        return clampX(position.x + direction * dice.range(minimum, maximum) * scale)
    }

    /// In follow mode, run after the pointer once it gets far enough away.
    private func startChasingIfNeeded(_ pointer: CGPoint) -> Bool {
        guard followCursor, !deepSleep, !isWaiting else { return false }
        guard pointer.x >= world.minX - 1, pointer.x <= world.maxX + 1 else { return false }
        let patience: CGFloat = isResting ? 230 : 95
        guard abs(pointer.x - position.x) > patience * scale else { return false }
        if state == .sleep { awakeFor = 0 }
        startMoving(.run, to: pointer.x)
        chasing = true
        return true
    }

    private func chooseNextActivity(_ pointer: CGPoint) {
        if followCursor {
            // Stay close, and doze off once the pointer has been still for a while.
            enter(pointerStillFor > 8 ? .loaf : .idle)
            return
        }
        let roll = dice.unit()
        let sleepy = 1 - energy
        // Tired sooner at night; at night it also often just settles down again.
        if awakeFor > Tune.tiredAfter * (0.35 + 2 * energy) && roll < 0.5 {
            enter(.loaf)
            return
        }
        if dice.chance(sleepy * 0.6) {
            enter(.loaf)
            return
        }
        if roll < 0.15 * energy, startJump() { return }
        if energy > 0.9 && dice.chance(0.12) {                                 // morning zoomies
            startMoving(.run, to: wanderTarget(from: 260, to: 800))
            return
        }
        switch roll {
        case ..<0.50:
            startMoving(.walk, to: wanderTarget(from: 70, to: 380))
        case ..<0.60:
            startMoving(.run, to: wanderTarget(from: 260, to: 800))       // zoomies
        case ..<0.72:
            // Wander over to see what the pointer is up to.
            let spot = clampX(pointer.x + dice.range(-40, 40) * scale)
            let onThisScreen = pointer.x >= world.minX && pointer.x <= world.maxX
            if onThisScreen && abs(spot - position.x) > 110 * scale {
                startMoving(.walk, to: spot)
            } else {
                enter(.idle)
            }
        case ..<0.84:
            enter(dice.chance(1.2 - energy) ? .loaf : .idle)                 // mornings are for being up and about
        default:
            enter(.idle)
        }
    }

    /// How high a jump can go here, in screen points (no jumping when squeezed into the menu bar).
    private var jumpHeadroom: CGFloat { world.topY - world.floorY - 75 * scale }

    /// A playful leap: a wiggle, then up and over in an arc. Returns false when there's no room.
    @discardableResult
    func startJump() -> Bool {
        guard !isAirborne, jumpHeadroom > 30 * scale else { return false }
        let range = walkableRange
        let distance = dice.range(90, 170) * scale
        if position.x + facing * distance > range.high || position.x + facing * distance < range.low {
            facing = -facing
        }
        guard position.x + facing * distance <= range.high + 1, position.x + facing * distance >= range.low - 1 else {
            return false
        }
        if state == .sleep { awakeFor = 0 }
        dizzy = false
        enter(.jump)
        // Pick the launch now so the arc lands about `distance` away.
        let height = min(dice.range(45, 80) * scale, jumpHeadroom)
        let up = sqrt(2 * Tune.gravity * height)
        velocity = CGVector(dx: facing * distance / (2 * up / Tune.gravity), dy: up)
        return true
    }

    private func updateJump(_ dt: CGFloat) {
        if !jumpLaunched {
            guard stayOnGround() else { return }
            if stateTime >= Self.windup {
                jumpLaunched = true
                squashSpeed = 3                                   // spring off the ground
            }
            return
        }
        velocity.dy = max(velocity.dy - Tune.gravity * dt, -Tune.terminalSpeed)
        position.x += velocity.dx * dt
        position.y += velocity.dy * dt
        let range = walkableRange
        if position.x < range.low || position.x > range.high {
            position.x = clamp(position.x, range.low, range.high)
            velocity.dx = 0
        }
        if position.y <= world.floorY && velocity.dy <= 0 {
            position.y = world.floorY
            squashSpeed = -clamp(-velocity.dy * 0.004, 1.2, 4)
            velocity = .zero
            enter(.land)
        }
    }

    private func updateIdle(_ dt: CGFloat, _ pointer: CGPoint) {
        guard stayOnGround() else { return }
        if startChasingIfNeeded(pointer) { return }

        // Turn around if what it's watching has been behind it for a moment.
        if (pointer.x - position.x) * facing < -60 * scale {
            behindFor += dt
            if behindFor > 0.9 {
                facing = -facing
                behindFor = 0
            }
        } else {
            behindFor = 0
        }

        if stateTime >= stateLength && !isWaiting { chooseNextActivity(pointer) }
    }

    private func updateMoving(_ dt: CGFloat, _ pointer: CGPoint) {
        guard stayOnGround() else { return }
        if chasing {
            if !followCursor {
                enter(.idle)
                return
            }
            targetX = clampX(pointer.x)
        } else if state == .walk, startChasingIfNeeded(pointer) {
            return
        }

        let gap = targetX - position.x
        let remaining = abs(gap)
        let closeEnough: CGFloat = chasing ? 34 * scale : 1.5
        if remaining <= closeEnough {
            enter(cheerOnArrival ? .happy : .idle)
            return
        }

        let running = state == .run
        var speed = (running ? Tune.runSpeed : Tune.walkSpeed) * scale
        if chasing { speed += min(remaining * 1.2, 320 * scale) }      // hurry when far behind
        facing = gap > 0 ? 1 : -1
        let step = min(remaining, speed * dt)
        position.x += facing * step
        gait += step / ((running ? Tune.runStride : Tune.walkStride) * scale)
    }

    private func updateLoaf(_ pointer: CGPoint) {
        guard stayOnGround() else { return }
        if startChasingIfNeeded(pointer) { return }
        guard stateTime >= stateLength else { return }
        if napRequested || followCursor || awakeFor > Tune.tiredAfter || dice.chance(0.45 + (1 - energy) * 0.5) {
            enter(.sleep)
        } else {
            enter(.idle)
        }
    }

    private func updateSleep(_ dt: CGFloat, _ pointer: CGPoint) {
        guard stayOnGround() else { return }
        if startChasingIfNeeded(pointer) { return }

        emitClock -= dt
        if emitClock <= 0 {
            emitClock = 1.5
            particles.append(Particle(kind: .zee,
                                      position: CGPoint(x: facing * 27, y: 38),
                                      velocity: CGVector(dx: facing * 6, dy: 12),
                                      life: 2.8, size: 2.6, wobble: dice.range(0, 6.28)))
        }
        if stateTime >= stateLength {
            awakeFor = 0
            enter(.stretch)
        }
    }

    private func updateStretch() {
        guard stayOnGround() else { return }
        if stateTime >= stateLength { enter(.idle) }
    }

    private func updateHappy(_ dt: CGFloat) {
        guard stayOnGround() else { return }
        emitClock -= dt
        if emitClock <= 0 && stateTime < stateLength - 0.5 {
            emitClock = 0.28
            particles.append(Particle(kind: .heart,
                                      position: CGPoint(x: facing * 13 + dice.range(-12, 12), y: 62 + dice.range(0, 6)),
                                      velocity: CGVector(dx: dice.range(-7, 7), dy: dice.range(22, 32)),
                                      life: 1.3, size: dice.range(4.2, 6), wobble: dice.range(0, 6.28)))
        }
        if stateTime >= stateLength { enter(.idle) }
    }

    private func updateHeld(_ dt: CGFloat, _ pointer: CGPoint) {
        // Ease the scruff under the pointer, so it ends up hanging from where it's held.
        let scruff = CGVector(dx: Rig.scruff.x * facing * scale, dy: Rig.scruff.y * scale)
        let settle = approach(rate: 14, dt: dt)
        grabOffset.dx = mix(grabOffset.dx, scruff.dx, settle)
        grabOffset.dy = mix(grabOffset.dy, scruff.dy, settle)

        let next = CGPoint(x: pointer.x - grabOffset.dx, y: pointer.y - grabOffset.dy)
        let smooth = approach(rate: 18, dt: dt)
        carrySpeed.dx = mix(carrySpeed.dx, (next.x - position.x) / dt, smooth)
        carrySpeed.dy = mix(carrySpeed.dy, (next.y - position.y) / dt, smooth)
        position = next
    }

    private func updateFall(_ dt: CGFloat) {
        velocity.dy = max(velocity.dy - Tune.gravity * dt, -Tune.terminalSpeed)
        position.x += velocity.dx * dt
        position.y += velocity.dy * dt

        // Bounce off the sides of the screen.
        let range = walkableRange
        if position.x < range.low {
            position.x = range.low
            velocity.dx = abs(velocity.dx) * 0.5
        } else if position.x > range.high {
            position.x = range.high
            velocity.dx = -abs(velocity.dx) * 0.5
        }

        guard position.y <= world.floorY, velocity.dy <= 0 else { return }
        let impact = -velocity.dy
        position.y = world.floorY
        squashSpeed = -clamp(impact * 0.004, 1.2, 7)
        if thrown && impact > 1500 { dizzy = true }
        if impact > 950 && bounces < 2 {
            bounces += 1
            velocity.dy = impact * 0.3
            velocity.dx *= 0.6
        } else {
            velocity = .zero
            enter(.land)
        }
    }

    private func updateLand() {
        guard stayOnGround() else { return }
        if stateTime >= stateLength {
            dizzy = false
            enter(.idle)
        }
    }

    private func updateSprings(_ dt: CGFloat) {
        let rest: CGFloat
        switch state {
        case .held:
            // The body trails behind the hand that's carrying it.
            rest = Tune.hangAngle - clamp(carrySpeed.dx * facing * 0.0007, -0.6, 0.6)
        case .fall:
            rest = clamp(-velocity.dx * facing * 0.00035, -0.45, 0.45)
        default:
            rest = 0
        }

        // Small fixed steps keep the springs stable when frames are slow.
        let steps = max(1, Int((dt * 120).rounded(.up)))
        let h = dt / CGFloat(steps)
        for _ in 0..<steps {
            tiltSpeed += (-95 * (tilt - rest) - 8.5 * tiltSpeed) * h
            tilt += tiltSpeed * h
            squashSpeed += (-260 * squash - 15 * squashSpeed) * h
            squash += squashSpeed * h
        }
        squash = clamp(squash, -0.42, 0.35)

        crouch = mix(crouch, isResting ? 1 : 0, approach(rate: 9, dt: dt))
    }

    private func updateFace(_ dt: CGFloat, _ pointer: CGPoint) {
        let head = CGPoint(x: position.x + Rig.headRest.x * facing * scale, y: position.y + Rig.headRest.y * scale)
        let dx = pointer.x - head.x, dy = pointer.y - head.y
        let distance = hypot(dx, dy)
        var target = CGVector.zero
        if distance > 1 {
            let reach = min(1, distance / (140 * scale))
            target = CGVector(dx: dx / distance * reach, dy: dy / distance * reach)
        }
        let follow = approach(rate: 10, dt: dt)
        look.dx = mix(look.dx, target.dx, follow)
        look.dy = mix(look.dy, target.dy, follow)

        if clock >= nextBlink {
            blinkStart = clock
            nextBlink = clock + (dice.chance(0.2) ? 0.32 : dice.range(2.2, 6))
        }
        let progress = (clock - blinkStart) / 0.17
        blink = progress < 1 ? sin(.pi * progress) : 0
    }

    private func updateParticles(_ dt: CGFloat) {
        guard !particles.isEmpty else { return }
        for i in particles.indices {
            particles[i].age += dt
            let drift = sin(particles[i].age * 5 + particles[i].wobble) * 6
            particles[i].position.x += (particles[i].velocity.dx + drift) * dt
            particles[i].position.y += particles[i].velocity.dy * dt
        }
        particles.removeAll { $0.age >= $0.life }
    }

    // MARK: - Pose

    var pose: Pose {
        var p = Pose()
        p.facing = facing
        p.look = look
        p.blink = blink
        p.crouch = crouch
        p.squash = squash
        p.bodyAngle = tilt
        p.breath = sin(clock * 1.9)
        p.tailSway = sin(clock * 1.6)

        switch state {
        case .idle:
            let y = stateTime - yawnAt
            if y > 0 && y < 1.3 {                                  // a big yawn: eyes shut, mouth wide, head up
                p.eyes = .happy
                p.mouth = .open
                p.headAngle = 0.18 * sin(.pi * y / 1.3)
            }

        case .stretch:
            // Front paws reach forward, back end goes up, then it settles.
            let t = clamp(stateTime / stateLength, 0, 1)
            let amount = sin(.pi * min(1, t * 1.25))
            p.bodyAngle += -0.26 * amount
            p.legAngle = [-0.15 * amount, 0.75 * amount, -0.1 * amount, 0.85 * amount]
            p.headDrop = 2.5 * amount
            p.tailLift = 1
            p.tailSway = 0.25 * sin(stateTime * 3)
            if t > 0.15 && t < 0.7 {
                p.eyes = .happy
                p.mouth = .open
            }

        case .walk:
            // Trot: diagonal legs move together.
            let cycle = gait * 2 * .pi
            let phases: [CGFloat] = [cycle, cycle + .pi, cycle + .pi, cycle]
            p.legAngle = phases.map { 0.42 * sin($0) }
            p.legLift = phases.map { 2.6 * max(0, cos($0)) }
            p.bob = abs(sin(cycle))
            p.tailLift = 0.9
            p.tailSway = 0.7 * sin(cycle)

        case .run:
            // Gallop: the front pair and the back pair take turns.
            let cycle = gait * 2 * .pi
            let phases: [CGFloat] = [cycle + .pi, cycle, cycle + .pi + 0.45, cycle + 0.45]
            p.legAngle = phases.map { 0.75 * sin($0) }
            p.legLift = phases.map { 4.5 * max(0, cos($0)) }
            p.bob = 2.4 * abs(sin(cycle))
            p.bodyAngle += -0.05 + 0.06 * sin(cycle)
            p.tailLift = 0.15
            p.tailSway = 0.5 * sin(cycle)

        case .loaf:
            p.blink = max(blink, 0.42 * crouch)                   // heavy eyelids
            p.tailLift = -0.55
            p.tailSway *= 0.4

        case .sleep:
            p.eyes = .asleep
            p.headDrop = 3 * crouch
            p.breath = 1.6 * sin(clock * 1.2)
            p.tailLift = -0.55
            p.tailSway = 0

        case .happy:
            let fade = max(0, 1 - stateTime / stateLength)
            p.eyes = .happy
            p.mouth = .open
            p.blush = 1
            p.hop = 6 * abs(sin(stateTime * 9)) * fade
            p.headAngle = 0.09 * sin(stateTime * 9)
            p.tailLift = 1
            p.tailSway = sin(stateTime * 14)

        case .held:
            p.airborne = true
            p.shadow = 0
            p.eyes = .wide
            p.mouth = .tiny
            p.legStretch = 1.2
            let swing = clamp(-tiltSpeed * 0.07, -0.5, 0.5)       // legs lag behind the body's swing
            p.legAngle = [swing - 0.1, swing + 0.12, swing - 0.02, swing + 0.22]
            p.headAngle = tilt * 0.4
            p.tailLift = -0.9
            p.tailSway = clamp(tiltSpeed * 0.2, -1, 1)

        case .fall:
            p.airborne = true
            p.shadow = 0
            p.eyes = .wide
            p.mouth = .open
            let flail = 0.2 * sin(clock * 26)
            p.legAngle = [-0.6 + flail, 0.6 - flail, -0.4 - flail, 0.75 + flail]
            p.headAngle = tilt * 0.4
            p.tailLift = velocity.dy < 0 ? 1 : 0.2

        case .jump:
            p.shadow = jumpLaunched ? 0.4 : 1
            if !jumpLaunched {
                // Crouch and wiggle the back end before taking off.
                let t = min(1, stateTime / Self.windup)
                p.bob = -2.5 * t
                p.bodyAngle += -0.1 * t
                p.tailLift = 0.2
                p.tailSway = 0.8 * sin(stateTime * 32)
                p.legAngle = [0.25 * sin(stateTime * 32), -0.15, -0.25 * sin(stateTime * 32), -0.1]
            } else if velocity.dy > 0 {
                // Rising: stretched out, front paws reaching ahead, back legs pushing off behind.
                p.airborne = true
                p.legStretch = 1.25
                p.bodyAngle += 0.22
                p.legAngle = [-1.15, 1.05, -0.95, 1.25]
                p.tailLift = 0.05
                p.tailSway = 0
                p.headAngle = -0.12
            } else {
                // Coming down: tipping forward, front paws ready to land, tail up for balance.
                p.airborne = true
                p.legStretch = 1.15
                p.bodyAngle += -0.2
                p.legAngle = [-0.95, 0.5, -0.75, 0.7]
                p.tailLift = 0.85
                p.tailSway = 0.2
                p.headAngle = 0.15
            }

        case .land:
            if dizzy {
                let fade = max(0, 1 - stateTime / stateLength)
                p.eyes = .dizzy
                p.dizzyPhase = stateTime
                p.bodyAngle += 0.06 * sin(stateTime * 10) * fade
                p.headAngle = 0.12 * sin(stateTime * 5)
                p.tailLift = 0.1
            }
        }
        return p
    }

    /// For previews and tests: jump straight to a moment of a given state and return its pose.
    func previewPose(_ state: State, time: CGFloat = 0.3, gait: CGFloat = 0, tilt: CGFloat = 0,
                     look: CGVector = .zero, blink: CGFloat = 0, dizzy: Bool = false, facing: CGFloat = 1,
                     yawning: Bool = false) -> Pose {
        self.yawnAt = yawning ? time - 0.6 : .infinity
        self.state = state
        self.stateTime = time
        self.stateLength = state == .happy ? 1.8 : state == .stretch ? 1.7 : 2
        self.clock = time
        self.gait = gait
        self.tilt = tilt
        self.tiltSpeed = 0
        self.squash = 0
        self.look = look
        self.blink = blink
        self.dizzy = dizzy
        self.facing = facing
        self.crouch = isResting ? 1 : 0
        if state == .jump {                       // time < windup: wind-up; then rising until 0.6, then falling
            self.jumpLaunched = time >= Self.windup
            self.velocity = CGVector(dx: 300, dy: time < 0.6 ? 500 : -500)
        }
        return pose
    }
}
