say("A car engine turns burning fuel into motion. At its heart is a cylinder with a piston that slides up and down inside it.");
const block = pistonCylinder({ bore: 0.9, stroke: 2.2, at: [0, 0, 0] });
label(block.anchor("cylinder"), "Cylinder");
label(block.anchor("piston"), "Piston");

say("The piston's rod connects to a crankshaft. As the piston pushes down, the crank swings around, turning that up and down push into spinning.");
const cr = crank({ throw: 0.7, journal: 0.18, rodLength: 2, axis: "z" });
attach(cr, "pin", block.anchor("rod"));
label(cr.anchor("shaft"), "Crankshaft");

say("On the spinning shaft sits a heavy flywheel. Its weight keeps the crank turning smoothly between the pushes, and it drives the car's gearbox.");
const fly = gear({ teeth: 30, radius: 1.5, thickness: 0.4, bore: 0.2, axis: "z" });
attach(fly, "hub", cr.anchor("shaft"));
label(fly, "Flywheel");

say("At the top of the cylinder are two valves. The intake valve lets air and fuel in through this pipe, and the exhaust valve lets burnt gas out through that one.");
const hp = pos(block.anchor("head"));
const intake = valve({ style: "poppet", diameter: 0.4, at: [hp[0] - 0.3, hp[1] + 0.1, hp[2]] });
const exhaust = valve({ style: "poppet", diameter: 0.4, at: [hp[0] + 0.3, hp[1] + 0.1, hp[2]] });
const ip = pos(intake.anchor("stem"));
const ep = pos(exhaust.anchor("stem"));
const inPipe = pipe({ path: [ip, [ip[0] - 0.4, ip[1] + 0.5, ip[2]], [ip[0] - 1.6, ip[1] + 0.9, ip[2]]], radius: 0.18, role: "cold" });
const exPipe = pipe({ path: [ep, [ep[0] + 0.4, ep[1] + 0.5, ep[2]], [ep[0] + 1.6, ep[1] + 0.9, ep[2]]], radius: 0.18, role: "hot" });
label(inPipe, "Intake");
label(exPipe, "Exhaust");

say("Fresh air and fuel flow in, the piston squeezes them, and a spark lights the mixture. The blast of hot gas shoves the piston down, and then the exhaust leaves.");
flow([pos(inPipe.anchor("end")), pos(inPipe.anchor("middle")), pos(inPipe.anchor("start"))], "air");
flow([pos(exPipe.anchor("start")), pos(exPipe.anchor("middle")), pos(exPipe.anchor("end"))], "heat");
highlight(block.anchor("head"));

say("So the engine repeats four steps: breathe in, squeeze, burn and push, then breathe out. The piston, crankshaft and flywheel turn that cycle into steady rotation.");
highlight(cr);
highlight(fly);