say("A jet engine pulls in air, squeezes it, burns fuel in it and blasts it out the back. The outer casing is cut open so you can see inside.");
const engine = turbofan({ show: ["nacelle"] });
label(reveal(engine, "nacelle"), "Casing");

say("At the front, a huge fan pulls air in. Most of it goes around the core, and that cool bypass air makes most of the push.");
label(reveal(engine, "fan"), "Fan");
reveal(engine, "bypass");

say("The rest of the air goes into the core, where rows of small blades squeeze it tighter and tighter.");
label(reveal(engine, "compressor"), "Compressor");

say("Fuel sprays into the squeezed air and burns in a ring of burners. The hot gas expands fast.");
label(reveal(engine, "combustor"), "Combustor");

say("The hot gas spins the turbine, and a long shaft carries that spin forward to turn the fan and the compressor.");
label(reveal(engine, "turbine"), "Turbine");
label(reveal(engine, "core"), "Shaft");

say("What is left rushes out the back as a fast, hot jet, and that jet pushes the engine forward.");
label(reveal(engine, "exhaust"), "Hot jet");
