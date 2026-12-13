say("A car engine turns burning fuel into motion. Its heavy engine block is the housing, and everything that does the work sits inside it.");
const block = chamber({ width: 3.4, height: 3.6, depth: 2, wall: 0.18, role: "shell" });
label(block, "Engine block");

say("Inside the block, a piston slides up and down in a cylinder. This up and down push is where the engine's power comes from.");
const cyl = pistonCylinder({ bore: 0.6, stroke: 1.6, at: [0, 0.5, 0] });
attach(cyl, "center", block.anchor("center"));
label(cyl.anchor("piston"), "Piston");
highlight(cyl.anchor("piston"));

say("The piston hangs on a connecting rod, and the rod turns the crankshaft below it. The crank changes the up and down push into spinning.");
const cr = crank({ throw: 0.5, journal: 0.15, rodLength: 1.6, axis: "z" });
attach(cr, "pin", cyl.anchor("rod"));
label(cr.anchor("shaft"), "Crankshaft");

say("At the top, an intake valve lets fresh air and fuel in, and an exhaust valve lets burnt gas out.");
const vIn = valve({ style: "poppet", diameter: 0.4, at: [-0.6, 1.8, 0] });
const vEx = valve({ style: "poppet", diameter: 0.4, at: [0.6, 1.8, 0] });
const intake = pipe({ path: [[-2.8, 3.2, 0], [-0.6, 3.2, 0], pos(vIn)], radius: 0.12 });
const exhaust = pipe({ path: [pos(vEx), [0.6, 3.2, 0], [2.8, 3.2, 0]], radius: 0.12 });
label(vIn, "Intake valve");
label(vEx, "Exhaust valve");

say("A spark lights the squeezed mixture, and the hot gas pushes the piston down hard. Then the piston rises and pushes the burnt gas out through the exhaust pipe.");
flow([[-2.8, 3.2, 0], [-0.6, 3.2, 0], pos(vIn)], "air");
flow([pos(vEx), [0.6, 3.2, 0], [2.8, 3.2, 0]], "gas");
flow([pos(cyl.anchor("head")), pos(cyl.anchor("piston"))], "heat");
label(exhaust, "Exhaust pipe");

say("So the engine repeats four steps: air in, squeeze, burn, and exhaust out. Each burn gives the crankshaft a push that finally drives the wheels.");
highlight(cr);
highlight(cyl);