say("A car engine turns fuel into motion by burning it in small, controlled pushes. At its heart is a cylinder with a piston that slides up and down inside it.");
const engine = pistonCylinder({ bore: 0.9, stroke: 2.4, at: [0, 0.8, 0] });
label(engine.anchor("cylinder"), "Cylinder");
label(engine.anchor("piston"), "Piston");

say("The piston is linked by a rod to the crankshaft, which turns the up and down push into spinning. That spin is what eventually drives the wheels.");
const cr = crank({ throw: 0.8, journal: 0.2, rodLength: 2.4, at: [0, -1.6, 0], axis: "z" });
label(cr.anchor("shaft"), "Crankshaft");
const crankBearing = bearing({ radius: 0.5, width: 0.3, at: [0, -1.6, 0.9], axis: "z" });

say("On top, two valves open and close. The intake valve lets air and fuel in, and the exhaust valve lets burnt gas out. Springs snap each valve shut.");
const intakeValve = valve({ style: "poppet", diameter: 0.7, at: [-0.9, 2.9, 0] });
const exhaustValve = valve({ style: "poppet", diameter: 0.7, at: [0.9, 2.9, 0] });
label(intakeValve, "Intake valve");
label(exhaustValve, "Exhaust valve");
const spring1 = spring({ coils: 7, radius: 0.25, length: 1.2, at: [-0.9, 4.0, 0] });
const spring2 = spring({ coils: 7, radius: 0.25, length: 1.2, at: [0.9, 4.0, 0] });

say("Fresh air and fuel flow in through the intake pipe on the left, and used gas leaves through the exhaust pipe on the right.");
const intakePipe = pipe({ path: [[-3.2, 4.2, 0], [-2.2, 4.2, 0], [-1.4, 3.6, 0], [-0.9, 3.0, 0]], radius: 0.25, role: "cold" });
const exhaustPipe = pipe({ path: [[0.9, 3.0, 0], [1.4, 3.6, 0], [2.2, 4.2, 0], [3.2, 4.2, 0]], radius: 0.25, role: "hot" });
label(intakePipe, "Intake pipe");
label(exhaustPipe, "Exhaust pipe");
flow([[-3.2, 4.2, 0], [-2.2, 4.2, 0], [-1.4, 3.6, 0], [-0.9, 3.0, 0], [-0.4, 2.2, 0]], "air");
flow([[0.4, 2.2, 0], [0.9, 3.0, 0], [1.4, 3.6, 0], [2.2, 4.2, 0], [3.2, 4.2, 0]], "gas");

say("Now the spark plug fires. It lights the squeezed mixture, which burns and expands with force, shoving the piston down. This is the power stroke.");
const plugBody = cyl(0.14, 1.0, { at: [0, 3.5, 0], role: "metal" });
const plugTip = cone(0.18, 0.4, { at: [0, 2.8, 0], rot: [Math.PI, 0, 0], role: "accent" });
label(plugBody, "Spark plug");
const burn = sphere(0.45, { at: [0, 1.9, 0], role: "hot" });
animate(burn, "pulse", { speed: 3 });
highlight(burn);
flow([[0, 2.0, 0], [0, 1.0, 0], [0, 0.2, 0]], "heat");

say("A heavy flywheel on the crankshaft keeps everything spinning smoothly between pushes, and a gear passes the turning power on toward the wheels.");
const flywheel = wheel({ radius: 1.3, spokes: 8, tire: 0.12, width: 0.3, at: [2.6, -1.6, 0] });
label(flywheel, "Flywheel");
const outGear = gear({ teeth: 14, radius: 0.8, thickness: 0.3, at: [-2.6, -1.6, 0] });
label(outGear, "Drive gear");
const drive = shaft({ length: 5.2, radius: 0.12, axis: "x", at: [0, -1.6, -0.8] });
animate(drive, "spin", { speed: 1 });

say("So the engine repeats four steps again and again: air in, squeeze, burn and push, then exhaust out. Many fast pushes together make the smooth power that moves the car.");
highlight(engine);
highlight(cr);