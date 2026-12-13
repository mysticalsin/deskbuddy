say("A refrigerator does not make cold. It moves heat from inside the box to the outside, using a liquid that is pumped around a loop. First, here is the insulated cabinet.");
const fridge = chamber({ width: 3.2, height: 5, depth: 2.2, wall: 0.2, role: "shell" });
label(fridge, "Insulated cabinet");

say("Inside the top sits the evaporator, a cold coil. The liquid in it boils and soaks up heat from the food space.");
const evap = coil({ passes: 5, width: 2, radius: 0.06, fins: true, at: [0, 1.3, 0], role: "cold" });
label(evap, "Evaporator");
highlight(evap);

say("At the bottom, the compressor squeezes the gas, which makes it hot and high pressure.");
const comp = compressor({ radius: 0.6, height: 1, style: "scroll", at: [-0.8, -1.6, 0] });
label(comp, "Compressor");
const pipeEvapOut = pipe({ path: [pos(evap.anchor("outlet")), [pos(evap.anchor("outlet"))[0], pos(comp.anchor("inlet"))[1], pos(evap.anchor("outlet"))[2]], pos(comp.anchor("inlet"))], radius: 0.08, role: "cold" });
flow([pos(evap.anchor("outlet")), [pos(evap.anchor("outlet"))[0], pos(comp.anchor("inlet"))[1], pos(evap.anchor("outlet"))[2]], pos(comp.anchor("inlet"))], "gas");

say("The hot gas flows out to the condenser coil on the outside. There it gives its heat to the room air and turns back into a liquid.");
const cond = coil({ passes: 6, width: 2.4, radius: 0.06, fins: true, at: [2.3, -0.2, 0], rot: [0, 0, 1.5708], role: "hot" });
label(cond, "Condenser");
const a = pos(comp.anchor("outlet"));
const b = pos(cond.anchor("inlet"));
const pipeHot = pipe({ path: [a, [a[0], b[1], a[2]], b], radius: 0.08, role: "hot" });
flow([a, [a[0], b[1], a[2]], b], "gas");
flow([b, [b[0] + 0.8, b[1], b[2]]], "heat");

say("The liquid then squeezes through a tiny expansion valve. The pressure drops, and the liquid turns icy cold.");
const exp = valve({ style: "poppet", diameter: 0.4 });
attach(exp, "body", cond.anchor("outlet"));
label(exp, "Expansion valve");
const c = pos(exp.anchor("body"));
const d = pos(evap.anchor("inlet"));
const pipeCold = pipe({ path: [c, [c[0], d[1], c[2]], d], radius: 0.08, role: "fluid" });
flow([c, [c[0], d[1], c[2]], d], "liquid");

say("Back in the evaporator the cold liquid absorbs heat again, so the food stays cool. The loop repeats, carrying heat out, round and round.");
flow([[-0.8, 1.0, 0.6], [0.8, 0.9, 0.6], [0.8, -0.6, 0.6]], "air");
highlight(evap);