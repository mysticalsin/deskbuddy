say("Your lungs are two soft, spongy bags that swap air with your blood. Air comes in through the windpipe, the trachea, held open by rings of cartilage.");
const l = lungs({ show: ["trachea"] });
label(reveal(l, "trachea"), "Trachea");

say("It leads to the two lungs. The right lung has three lobes, and the left has two, with a notch where the heart sits.");
label(reveal(l, "lungs"), "Right lung");

say("Inside each lung the windpipe splits into the bronchi, which branch again and again into ever thinner tubes.");
label(reveal(l, "bronchi"), "Bronchi");

say("Under the lungs sits the diaphragm, a dome shaped muscle. When you breathe in, it tightens and flattens, pulling the lungs down and making them bigger.");
label(reveal(l, "diaphragm"), "Diaphragm");

say("At the very end of the thinnest tubes are tiny air sacs called alveoli, wrapped in blood vessels. Oxygen passes into the blood, and carbon dioxide passes out.");
label(reveal(l, "alveoli"), "Alveoli");

say("So breathing is a loop: the diaphragm pulls, air flows in through the trachea and bronchi, the alveoli trade gases, and the air flows out again.");
highlight(reveal(l, "diaphragm"));
