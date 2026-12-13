say("Breathing moves air in and out of your chest. Here is the chest cavity, a glass box that holds the lungs and the muscle underneath them.");
const chest = chamber({ width: 4, height: 4, depth: 2.5 });
const c = pos(chest.anchor("center"));
const fl = pos(chest.anchor("floor"));
const tp = pos(chest.anchor("top"));
label(chest, "Chest");

say("Under the lungs sits the diaphragm, a big dome shaped muscle. It is the main muscle that pulls you into a breath.");
const diaphragm = cyl(1.2, 0.5, { at: [c[0], fl[1] + 0.25, c[2]], role: "accent", solid: true });
label(diaphragm, "Diaphragm");
animate(diaphragm, "oscillate", { speed: 0.5 });

say("Air enters through the windpipe, called the trachea, which splits into two smaller tubes. These tubes are the bronchi, one for each lung.");
const trachea = pipe({ path: [[c[0], tp[1] + 0.8, c[2]], [c[0], c[1] + 1.0, c[2]]], radius: 0.18, flanges: false, role: "body" });
const bronchusL = pipe({ path: [[c[0], c[1] + 1.0, c[2]], [c[0] - 0.8, c[1] + 0.2, c[2]]], radius: 0.12, flanges: false, role: "body" });
const bronchusR = pipe({ path: [[c[0], c[1] + 1.0, c[2]], [c[0] + 0.8, c[1] + 0.2, c[2]]], radius: 0.12, flanges: false, role: "body" });
label(trachea, "Trachea");
label(bronchusL, "Bronchi");

say("Each bronchus leads into a lung, a soft spongy bag. The lungs have no muscle of their own, so they simply follow the movement around them.");
const lungProfile = [[0, -1.1], [0.6, -0.8], [0.85, 0], [0.7, 0.8], [0, 1.1]];
const lungL = lathe(lungProfile, { at: [c[0] - 1.0, c[1] - 0.5, c[2]], role: "organic", solid: true });
const lungR = lathe(lungProfile, { at: [c[0] + 1.0, c[1] - 0.5, c[2]], role: "organic", solid: true });
animate(lungL, "pulse", { speed: 0.5 });
animate(lungR, "pulse", { speed: 0.5 });
label(lungL, "Lung");

say("When you breathe in, the diaphragm tightens and moves down. This makes room, the lungs stretch bigger, and fresh air rushes down the trachea.");
flow([[c[0], tp[1] + 1.2, c[2]], [c[0], c[1] + 1.0, c[2]], [c[0] - 0.8, c[1] + 0.2, c[2]]], "air");
flow([[c[0], c[1] + 1.0, c[2]], [c[0] + 0.8, c[1] + 0.2, c[2]]], "air");
highlight(diaphragm);

say("At the ends of the tubes are tiny air sacs, where oxygen passes into the blood. Then the diaphragm relaxes, the lungs shrink, and the used air flows back out.");
const sacL = sphere(0.22, { at: [c[0] - 0.8, c[1] + 0.0, c[2]], role: "fluid" });
const sacR = sphere(0.22, { at: [c[0] + 0.8, c[1] + 0.0, c[2]], role: "fluid" });
label(sacL, "Air sacs");
flow([[c[0] + 0.8, c[1] + 0.2, c[2]], [c[0], c[1] + 1.0, c[2]], [c[0], tp[1] + 1.2, c[2]]], "gas");

say("So breathing is a cycle. The diaphragm moves down, air flows in and the lungs fill, then it moves up and the air flows out.");
highlight(lungL);
highlight(lungR);