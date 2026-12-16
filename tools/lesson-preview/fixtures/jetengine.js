say("A jet engine pulls in air, squeezes it, burns fuel in it and blasts it out the back. The outer casing is cut open so you can see inside.");
const nacelle = cutawayShell({ axis: "x", length: 5.9, radius: 1.84, endRadius: 1.5, wall: 0.18, openDeg: 148, at: [0, 0, 0] });
label(nacelle, "Casing");

say("At the front, a huge fan pulls air in. Most of it goes around the core, and that cool bypass air makes most of the push.");
const fan = bladeRing({ axis: "x", blades: 18, radius: 1.56, hub: 0.28, nose: true, twist: 0.8, at: [-2.14, 0, 0] });
label(fan, "Fan");
const bypass = airflow({ axis: "x", length: 7, radius: 1.56, hollow: 0.62, endRadius: 0.8, color: "cold", at: [0, 0, 0] });

say("The rest of the air goes into the core, where rows of small blades squeeze it tighter and tighter.");
const stageA = bladeRing({ axis: "x", blades: 24, radius: 0.74, hub: 0.35, twist: 0.5, at: [-1.0, 0, 0] });
const stageB = bladeRing({ axis: "x", blades: 28, radius: 0.7, hub: 0.43, twist: 0.5, at: [-0.62, 0, 0] });
const stageC = bladeRing({ axis: "x", blades: 32, radius: 0.66, hub: 0.5, twist: 0.5, at: [-0.24, 0, 0] });
label(stageB, "Compressor");

say("Fuel sprays into the squeezed air and burns in a ring of burners. The hot gas expands fast.");
const burner = combustor({ axis: "x", radius: 0.64, length: 0.72, cans: 10, at: [0.78, 0, 0] });
label(burner, "Combustor");

say("The hot gas spins the turbine, and a long shaft carries that spin forward to turn the fan and the compressor.");
const turbineA = bladeRing({ axis: "x", blades: 26, radius: 0.6, hub: 0.45, twist: -0.5, at: [1.46, 0, 0] });
const turbineB = bladeRing({ axis: "x", blades: 22, radius: 0.63, hub: 0.4, twist: -0.5, at: [1.84, 0, 0] });
const spool = shaft({ axis: "x", length: 4.2, radius: 0.145, collars: 4, at: [-0.1, 0, 0] });
label(turbineA, "Turbine");
label(spool, "Shaft");

say("What is left rushes out the back as a fast, hot jet, and that jet pushes the engine forward.");
const core = cutawayShell({ axis: "x", length: 4.6, radius: 0.94, endRadius: 0.5, wall: 0.12, openDeg: 148, at: [0.7, 0, 0] });
const jet = jetPlume({ axis: "x", length: 2.8, radius: 0.5, at: [3.5, 0, 0] });
label(jet, "Hot jet");
