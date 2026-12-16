say("A refrigerator does not make cold. It moves heat from inside the box to the outside, using a liquid that is pumped around a loop. First, here is the insulated cabinet.");
const f = fridge({ show: ["cabinet"] });
label(reveal(f, "cabinet"), "Insulated cabinet");

say("Inside the top sits the evaporator, a cold coil. The liquid in it boils and soaks up heat from the food space. Shelves and a freezer divider keep the food in zones.");
reveal(f, "shelves");
label(reveal(f, "evaporator"), "Evaporator");

say("At the bottom rear, in the machine bay, the compressor squeezes the gas, which makes it hot and high pressure.");
label(reveal(f, "compressor"), "Compressor");

say("The hot gas flows to the condenser coil on the outside. There it gives its heat to the room air and turns back into a liquid.");
label(reveal(f, "condenser"), "Condenser");

say("The liquid then squeezes through a tiny expansion valve. The pressure drops, and the liquid turns icy cold.");
label(reveal(f, "valve"), "Expansion valve");

say("Back in the evaporator the cold liquid absorbs heat again, so the food stays cool. The loop repeats, carrying heat out, round and round.");
reveal(f, "loop");
