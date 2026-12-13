say("A refrigerator does not make cold, it moves heat out of the food box and dumps it into your kitchen. Here is the insulated cabinet where your food sits.");
const fridge = cabinet({ width: 2.6, height: 4, depth: 1.8, shelves: 2, door: false, at: [-2, 2, 0] });
label(fridge, "Cabinet");

say("Inside the top of the cabinet is the evaporator coil. Very cold liquid refrigerant flows through it and soaks up heat from the air and food.");
const evap = coil({ passes: 5, width: 1.8, role: "cold", at: [-2, 3.2, 0] });
label(evap, "Evaporator");
flow([pos(evap.anchor("inlet")), pos(evap.anchor("outlet"))], "liquid");

say("The warmed refrigerant is now a gas, and the compressor sucks it out of the coil and squeezes it, which makes it hot and high pressure.");
const comp = compressor({ radius: 0.8, height: 1.4, style: "scroll", at: [3, 0.9, 0] });
label(comp, "Compressor");
const e1 = pos(evap.anchor("outlet"));
const c1 = pos(comp.anchor("inlet"));
const suction = pipe({ path: [e1, [e1[0], 0.9, e1[2] + 1.2], [c1[0], 0.9, e1[2] + 1.2], c1], radius: 0.09, role: "cold" });
flow([e1, [e1[0], 0.9, e1[2] + 1.2], [c1[0], 0.9, e1[2] + 1.2], c1], "gas");

say("The hot gas runs through the condenser coil on the outside. Here it loses its heat to the room air and turns back into a liquid.");
const cond = coil({ passes: 5, width: 1.8, role: "hot", at: [3, 3.4, 0] });
label(cond, "Condenser");
const c2 = pos(comp.anchor("outlet"));
const d1 = pos(cond.anchor("inlet"));
const hotPipe = pipe({ path: [c2, [c2[0], d1[1], c2[2]], d1], radius: 0.09, role: "hot" });
flow([c2, [c2[0], d1[1], c2[2]], d1], "heat");

say("The warm liquid then squeezes through a tiny expansion valve. Its pressure drops suddenly, so it turns icy cold and heads back to the evaporator.");
const exp = valve({ style: "poppet", diameter: 0.5, at: [0.3, 5.0, 0] });
label(exp, "Expansion valve");
const d2 = pos(cond.anchor("outlet"));
const e2 = pos(evap.anchor("inlet"));
const p1 = [d2[0], 5.0, d2[2]];
const p2 = [e2[0], 5.0, e2[2]];
const liquidPipe = pipe({ path: [d2, p1, p2, e2], radius: 0.09, role: "fluid" });
flow([d2, p1, p2, e2], "liquid");

say("So the refrigerant loops forever: it picks up heat inside, the compressor pushes it out, the condenser releases it, and the valve makes it cold again.");
highlight(evap);
highlight(comp);
highlight(cond);