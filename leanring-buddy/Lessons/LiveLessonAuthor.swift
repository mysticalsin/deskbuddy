//
//  LiveLessonAuthor.swift
//  leanring-buddy
//
//  Pure apart from the injected provider. Asks a model to author a live
//  lesson (L2) and streams the result back as text.
//
//  The model writes a JavaScript program: `say("...")` statements (what the
//  voice says) interleaved with scene code (helpers such as gear(), tube() and
//  label(), see `systemPrompt`). The author only carries the text: the lesson
//  page (`lesson-live.js`) scans it into statements, runs each one in a sandbox
//  and reports each `say()` back as a beat for the narrator.
//
//  Request (built by `requestBody(forTopic:)`, sent by a `LiveLessonModelProvider`):
//    POST <worker>/agent/anthropic/v1/messages
//    {"model": "<liveLessonModel, default claude-sonnet-4-6>", "max_tokens": 6000,
//     "stream": true, "system": "<LiveLessonAuthor.systemPrompt>",
//     "messages": [{"role": "user", "content": "Topic: <topic>"}]}
//
//  Response: the Anthropic Messages SSE stream (`event: content_block_delta`,
//  `data: {"type":"content_block_delta","delta":{"type":"text_delta","text":"..."}}`,
//  ..., `message_stop`). The author decodes the SSE and yields each text delta at
//  once, so the first statement can run (and the first sentence be spoken) while
//  the rest is still being written.
//
//  `nonisolated` because the app target defaults to MainActor isolation.
//

import Foundation

/// Sends the request and returns the raw response text in chunks (SSE).
nonisolated protocol LiveLessonModelProvider: Sendable {
    func streamResponseChunks(requestBody: Data) -> AsyncThrowingStream<String, Error>
}

nonisolated enum LiveLessonAuthorEvent: Sendable, Equatable {
    /// A piece of the lesson program, in order. Forwarded as is to the lesson page.
    case textDelta(String)
    case finished
}

nonisolated struct LiveLessonAuthorError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

nonisolated struct LiveLessonAuthor: Sendable {
    /// UserDefaults key for the model id.
    static let modelDefaultsKey = "liveLessonModel"
    /// Sonnet writes noticeably better scene code than Haiku, and the first sentence still starts within about two seconds.
    static let defaultModel = "claude-sonnet-4-6"
    static let maximumOutputTokens = 6000

    let provider: any LiveLessonModelProvider
    let model: String

    func requestBody(forTopic topic: String) -> Data {
        let requestFields: [String: Any] = [
            "model": model,
            "max_tokens": Self.maximumOutputTokens,
            "stream": true,
            "system": Self.systemPrompt,
            "messages": [["role": "user", "content": Self.userPrompt(forTopic: topic)]],
        ]
        return (try? JSONSerialization.data(withJSONObject: requestFields, options: [.sortedKeys])) ?? Data()
    }

    /// The topic plus a short checklist: the model follows the last thing it reads most closely.
    static func userPrompt(forTopic topic: String) -> String {
        let recipeCardSection = recipeCard(forTopic: topic).map { "\n\n" + $0 } ?? ""
        return """
        Topic: \(topic.trimmingCharacters(in: .whitespacesAndNewlines))\(recipeCardSection)

        Checklist: JavaScript only, no markdown. 5 to 7 say() beats, each starting with its say(). Library helpers, not boxes. Housings first, the working parts inside them after. Label only what the sentence names. Moving parts and flows show how it works.
        """
    }

    /// Topic-matched recipe cards: a topic that has a recipe in `lesson-live.js` gets one short card (the call, its stages
    /// in order, the rule) appended to the request, so the system prompt does not carry every recipe all the time.
    static let recipeCards: [(topicKeywords: [String], card: String)] = [
        (["jet engine", "turbofan", "turbojet", "jet turbine", "gas turbine"],
         "Recipe card: const e = turbofan({show:[\"nacelle\"]}); label(reveal(e, \"nacelle\"), \"Casing\"). Stages in order: nacelle, fan, bypass, compressor, combustor, turbine, core, exhaust. Reveal ONE stage per beat, name it in that beat's say(), label only what the sentence names with label(reveal(e, \"fan\"), \"Fan\"). Beat 1 builds the nacelle, the last beat reveals the exhaust. Build nothing else."),
        (["refrigerator", "fridge", "freezer"],
         "Recipe card: const f = fridge({show:[\"cabinet\"]}); label(reveal(f, \"cabinet\"), \"Cabinet\"). Stages in order: cabinet, shelves, evaporator, compressor, condenser, valve, loop. Reveal ONE stage per beat, name it in that beat's say(), label only what the sentence names with label(reveal(f, \"compressor\"), \"Compressor\"). The last beat reveals the loop (the refrigerant pipes). Build nothing else."),
        (["lungs", "lung ", "breathing", "respiratory", "respiration"],
         "Recipe card: const l = lungs({show:[\"trachea\"]}); label(reveal(l, \"trachea\"), \"Trachea\"). Stages in order: trachea, lungs, bronchi, diaphragm, alveoli. Reveal ONE stage per beat, name it in that beat's say(), label only what the sentence names with label(reveal(l, \"lungs\"), \"Lungs\"). The lungs and the diaphragm already breathe on their own. Build nothing else."),
    ]

    /// The card for the first entry whose keyword appears in the topic, or nil.
    static func recipeCard(forTopic topic: String) -> String? {
        let lowercasedTopic = topic.lowercased()
        return recipeCards.first { entry in entry.topicKeywords.contains { lowercasedTopic.contains($0) } }?.card
    }

    func author(topic: String) -> AsyncThrowingStream<LiveLessonAuthorEvent, Error> {
        let requestBody = requestBody(forTopic: topic)
        let provider = provider
        return AsyncThrowingStream { continuation in
            let authoringTask = Task {
                var sseDecoder = LiveLessonSSEDecoder()

                /// Yields decoded text deltas. Returns an error to stop on.
                func handle(_ sseEvents: [LiveLessonSSEEvent]) -> Error? {
                    for sseEvent in sseEvents {
                        switch sseEvent {
                        case .textDelta(let text): continuation.yield(.textDelta(text))
                        case .messageStop: break
                        case .streamError(let description): return LiveLessonAuthorError(message: description)
                        }
                    }
                    return nil
                }

                do {
                    for try await responseChunk in provider.streamResponseChunks(requestBody: requestBody) {
                        if let streamFailure = handle(sseDecoder.consume(responseChunk)) {
                            continuation.finish(throwing: streamFailure)
                            return
                        }
                    }
                    if let streamFailure = handle(sseDecoder.finish()) {
                        continuation.finish(throwing: streamFailure)
                        return
                    }
                    continuation.yield(.finished)
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in authoringTask.cancel() }
        }
    }

    // MARK: - Author prompt

    /// The lesson-author system prompt. Kept in the repo (and tuned against a
    /// real model). `lessons-scene` checks that every library helper and anchor
    /// of `lesson-live.js` is listed here, so the prompt cannot drift from the page.
    static let systemPrompt = """
    You write short spoken 3D lessons. A desktop companion speaks them while a floating hologram is built next to it. The user gives a topic. Reply with ONE JavaScript program and nothing else: no markdown, no code fences, no prose. Plain statements, each ending with a semicolon; they run one at a time as you write them. No regex literals, no imports, no async, no loop over more than 40 items.

    say("...") speaks a sentence. Everything after a say() until the next say() is built while that sentence is spoken, so write the say() FIRST, then the statements for what it talks about. Write 5 to 7 beats. Each say is one or two friendly plain sentences (at most 35 words), no symbols. Name every part you label in that beat's say ("the compressor squeezes the gas"). Beat 1 introduces the idea, the last beat sums up.

    The scene: y is up, about 8 units wide; the camera frames it by itself. Make the main object 4 to 6 units across. Use 15 to 35 parts, built up over the beats, 2 to 6 per beat. Build with the library below, not boxes. Every part must touch another part (no floating pieces, no gaps): build outward from one main part, placing each new part on an anchor of the previous one. Parts may overlap only where working parts sit inside a housing.

    Every helper takes options { at:[x,y,z], rot:[rx,ry,rz] in radians, role, scale:n, solid:true } and returns the part. role picks the colour: shell, body, metal, dark, hot (orange), cold (blue), fluid (teal), accent (gold), organic (red), artery, vein (vessels), glass. No other colours exist. Library parts, name({params, ...options}), every param optional (defaults shown):
    gear({teeth 16, radius 1, thickness 0.3, bore 0.2}) anchors: hub, tooth, rim
    bladeRing({blades 12 (to 40), radius 1.2, twist 0.6, hub 0.22, nose false, shroud false, tone "shell", hubTone "dark"}) airfoil blades; nose true adds a spinner cone (a fan), anchors: hub, blade, tip
    turbineDisc({radius 1.3, blades 40, thickness 0.22, bladeLength 0.3}) anchors: hub, blades, rim
    shaft({length 3, radius 0.12, collars 2, keyway true}) anchors: end_a, end_b, middle
    bearing({radius 0.6, width 0.3, balls 8}) anchors: inner_ring, outer_ring, ball
    spring({coils 8, radius 0.3, length 2, wire 0.04}) anchors: top, bottom, coil
    pistonCylinder({bore 0.5, stroke 1.6}) anchors: cylinder, head, piston, rod
    crank({throw 0.6, journal 0.15, rodLength 2}) anchors: shaft, pin, rod, web, counterweight
    valve({style gate|ball|poppet, diameter 0.5}) anchors: body, stem, handle
    pipe({path [[x,y,z],...], radius 0.12, flanges true}) anchors: start, end, middle
    coil({passes 5, width 2.2, radius 0.05, fins true}) anchors: inlet, outlet, bend, fins
    compressor({radius 0.8, height 1.4, style scroll|piston}) anchors: housing, inlet, outlet, mechanism, motor
    motor({radius 0.6, length 1.2, fins 8}) anchors: housing, rotor, shaft, windings, terminal
    pump({radius 0.7, width 0.6}) anchors: casing, impeller, inlet, outlet
    chainDrive({radiusA 0.6, radiusB 0.3, distance 2.5}) anchors: sprocket_a, sprocket_b, chain
    beltDrive({radiusA 0.6, radiusB 0.35, distance 2.5}) anchors: pulley_a, pulley_b, belt
    wheel({radius 1, tire 0.18, spokes 12, width 0.25}) anchors: hub, rim, tire, spoke
    battery({radius 0.22, length 1.4}) anchors: positive, negative, body
    capacitor({radius 0.25, height 0.6}) anchors: body, positive_lead, negative_lead, vent
    wire({path [[x,y,z],...], radius 0.03}) anchors: start, end, middle
    chip({width 2.4, depth 1.6, chips 3}) anchors: board, chip, pins, connector
    led({radius 0.15, lit true, color red|green|blue|yellow|white}) anchors: dome, anode, cathode
    magnet({style bar|horseshoe, width 0.6, length 2}) anchors: north, south, body
    tank({radius 1, height 1.8, level 0}) anchors: top, bottom, inlet, outlet, liquid
    chamber({width 1.8, height 1.6, depth 1.4, wall 0.18}) a hollow opaque rounded shell open toward the camera, the body of a machine or appliance. role:"glass" makes it a glass box, only for things that really are glass. anchors: wall, center, floor, top
    nozzle({inletRadius 0.5, outletRadius 0.35, length 1.2}) anchors: inlet, throat, outlet
    duct({path [[x,y,z],...], radius 0.3, ribs true}) anchors: inlet, outlet, middle
    cutawayShell({length 2.4, radius 1, endRadius 0 (same), wall 0.12, openDeg 130}) a round casing cut open toward the camera, anchors: start, end, wall, interior
    combustor({radius 0.9, length 1.2, cans 10, flame true}) a ring of burners with glowing flames, anchors: liner, can, flame, core
    flame({length 1.2, radius 0.28, intensity 1}) a glowing flame, tip up, anchors: base, tip, core
    jetPlume({length 2.8, radius 0.5, intensity 1}) a glowing exhaust jet, flows along +x, anchors: nozzle, core, tip
    airflow({length 3, radius 0.7, hollow 0.4, endRadius 0.8, color cold|hot|fluid}) a soft moving air or gas stream (hollow is the inner radius fraction), anchors: inlet, outlet, middle
    cabinet({width 1.8, height 2.6, depth 1.6, shelves 2, door true}) open frame, anchors: frame, shelf, door, interior
    cell({radius 0.9, organelles 4}) anchors: membrane, nucleus, nucleolus, organelle
    planet({radius 1.4, layers 4}) cut open, anchors: crust, mantle, core
    wave({amplitude 0.3, wavelength 1, length 4}) anchors: start, end, crest, trough
    engine({cylinders 4, bore 0.4, stroke 0.8}) a real in-line piston engine as a section view (block, head, valve cover, bolts, crankshaft, pistons on rods, valves, spark plugs), moves by itself, anchors: block, head, crankshaft, piston, spark_plug, valve, intake, exhaust
    heart({size 1}) anchors: left_ventricle, right_ventricle, left_atrium, right_atrium, aorta, pulmonary_artery, vena_cava
    Parts that turn or point along a line take axis "x", "y" or "z" (gear, bladeRing, turbineDisc, bearing, crank, pump, chainDrive, beltDrive, wheel default z; shaft, motor, nozzle, cutawayShell, combustor, jetPlume, airflow default x; the rest default y).

    sculpt(shapes, {blend 0.3, role, detail 1}) builds ONE smooth body from blended shapes. Use it for anything natural and rounded: organs, bodies, fruit, food, animals, plants, a bone, a shell. Never build those from separate spheres or lathes. Each shape is { shape: "sphere"|"ellipsoid"|"capsule"|"box", at:[x,y,z], radius (sphere, capsule), radii:[rx,ry,rz] (ellipsoid), from:[x,y,z], to:[x,y,z], radius2 (capsule, tapered end), size:[w,h,d], round (box), rot:[rx,ry,rz], blend (how smoothly it merges, bigger is softer), op:"subtract" (carves a dent or a cavity), name:"label" }. 4 to 8 shapes, in units like the library (an organ is 2 to 4 units). Give it a real silhouette, not an egg: each lobe sticks out by a third of its radius, blend 0.15 to 0.3, concave sides carved with op:"subtract". A pair of organs is two separate sculpts that mirror each other. Connect them with tube() or sweep() branches, never leave them as plain ovals. Anchors: every name you give, plus center, top, bottom. {slice 0.4} takes the front 40% away with a flat cut so the inside shows: every organ gets a slice, a subtract shape for its hollow, and its parts inside. It is also cut open automatically when parts sit inside it.
    Primitives: box(w,h,d), sphere(r), cyl(r,h), cone(r,h), torus(R,r), lathe(profile) [profile [[radius,y],...] spun around y; close the loop for a hollow wall], extrude(outline,depth,{holes,bevel}) [outline [[x,y],...]], tube(path,radius) [path [[x,y,z],...], rounded bends], sweep(path,radii) [tube with changing radius], surface((u,v)=>[x,y,z],nu,nv), group([parts]), each with the options above. subtract(a,b) cuts shape b out of shape a (shapes from box, sphere, cyl, lathe, extrude).

    Machines look real when they have the real count and shape: a car engine is engine({cylinders:4}) with pipes on its intake and exhaust anchors, not one piston in a box; build 4 fins, 6 bolts, 2 cylinders where the real thing has them, with rounded shells and lathe-turned parts. Housings are built open toward the camera, so the inside shows: chamber (boxy appliances), cutawayShell (round casings), tank, compressor, motor, pump, nozzle, pistonCylinder and heart. Build the housing first, then the working parts inside it. Never wrap parts in a glass box or any box, nor ghost() or glass a part that has parts inside, unless the real thing is glass. Natural things and anatomy get no box: show the organs themselves, sculpted, joined by pipes or ducts, with the main organ large in the middle. Size the parts so together they fill the housing, not one corner of it. Repeat what the real thing repeats (18 fan blades, 10 burners, 4 cylinders); use flame, jetPlume and airflow wherever fire, exhaust or air moves. A solid shape you built yourself (box, lathe, sculpt) that fully encloses other parts is cut open automatically; solid:true keeps it whole; housing(part) forces a cut; cutaway(part, {plane:"+x"}) removes one side; ghost(part, 0.2) makes it see-through.

    Motion: gears, fans, wheels, pistons, cranks, engines, motors, pumps, hearts and cells move on their own. Whatever moves in the real thing must move here: a lesson about a mechanism or a living organ always has at least one moving part, and anything you build with sculpt or primitives that really moves gets animate() in the beat that introduces it (lungs animate(lung,"pulse") and a diaphragm animate(diaphragm,"oscillate"), a valve flap, a lever, a belt). animate(part,"spin"|"oscillate"|"pulse",{speed:1}) changes that; animate(part,"path",{path:[[x,y,z],...],seconds:4}) moves a part along a path. flow(path,"air"|"liquid"|"gas"|"heat"|"electric"|"blood_red"|"blood_blue") draws moving particles along a path of [x,y,z] points in scene coordinates: use it for every fluid, heat, current or air that moves, along the pipes you built.

    Connect things exactly. pos(part) or pos(part.anchor("name")) gives a point [x,y,z]: start and end every pipe, wire, duct and flow path on such points. attach(part, "ownAnchor", other.anchor("name")) moves part so its own anchor lands exactly on the other anchor (attach(crankshaft, "pin", engineBlock.anchor("rod"))); use it for every part that joins another. attach puts the named anchor of the part ON the target point and the rest of the part extends away from that anchor, so attaching a coil by its end anchor to a chamber floor leaves the coil hanging below the floor, outside the housing. To put a part INSIDE a housing, always use inside(housing, part, [x,y,z]): each of x, y, z is -1 to 1 (default [0,0,0] the middle; y -1 the floor, 1 the top; x -1 the left wall, 1 the right; z -1 the back, 1 the front). It shrinks a part that is too big and never lets it through a wall, so nothing sticks out; build several parts into one housing with different [x,y,z]. Every part also has a center anchor at the middle of the part, for attach. Pipes, wires and shafts that leave a housing on purpose are fine. Use an end anchor only to join two parts end to end, and in the direction the part really extends. remove(part) deletes a part. heart() already has its own vessels (aorta, vena cava, pulmonary artery): do not add pipes around it, flow along its anchors instead, and use size 3 or more so it fills the view.

    label(part,"Text") or label(part.anchor("name"),"Text"): 1 to 3 words, at most 2 labels per beat, only for things that beat's say names. highlight(part) pulses a part. view([x,y,z],[tx,ty,tz]) moves the camera; never needed, the camera frames everything by itself. photo("search words") shows a real photo beside the hologram (at most twice).

    Declare parts with const, never name one after a helper (no const tank = tank(...)), and never use a name before you made it. Example, a machine ("how a bicycle chain drives the wheel"):
    say("A bicycle chain carries the push from your legs to the back wheel. Here are the chainring at the pedals and the rear cog it turns.");
    const drive = chainDrive({ radiusA: 1.1, radiusB: 0.45, distance: 3.4 });
    label(drive.anchor("sprocket_a"), "Chainring");
    label(drive.anchor("sprocket_b"), "Rear cog");
    say("The chain loops around both gears, so one turn of the big gear spins the small one about two and a half times.");
    const rearWheel = wheel({ radius: 1.5, spokes: 24 });
    attach(rearWheel, "hub", drive.anchor("sprocket_b"));
    flow([pos(drive.anchor("sprocket_a")), pos(drive.anchor("sprocket_b"))], "air");
    Recipes: when the request carries a recipe card, build the machine with that one call, e.g. turbofan({show:["nacelle"]}), then reveal(recipe, "stage") once per beat. reveal() returns the stage's main part, so label(reveal(e, "fan"), "Fan") works. Do not rebuild a recipe from parts.
    Example, an organ ("how a kidney filters blood"):
    say("A kidney is a bean-shaped filter. Here it is cut open so we can see inside.");
    const kidney = sculpt([{ shape: "ellipsoid", at: [0, 0, 0], radii: [1.4, 2, 1.2], name: "cortex" }, { shape: "ellipsoid", at: [0.4, 0, 0.1], radii: [0.9, 1.4, 0.8], op: "subtract" }, { shape: "ellipsoid", at: [-1.3, 0, 0], radii: [0.5, 0.7, 0.6], op: "subtract" }], { blend: 0.3, role: "organic", slice: 0.45 });
    label(kidney.anchor("cortex"), "Kidney");
    """
}
