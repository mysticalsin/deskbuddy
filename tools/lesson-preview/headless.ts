// Runs a lesson program (say() + scene code) through the REAL page code (lesson-live.js) with no browser
// and no GPU: scanner, sandbox, helper API, world. Reports what can be measured on the CPU: statements run
// and skipped, beats, parts, triangles, floating parts, CSG cutaways and whether the framing fits the panel.
// Used by the lessons-scene tests and by `bun tools/lesson-preview/headless.ts <program.js> ...`.
// (Frame times, snapshots and corner alpha need a real web view: use run.sh.)

import { readFileSync } from "node:fs";
import { join } from "node:path";

const lessonsDirectory = join(import.meta.dir, "../../leanring-buddy/Lessons");
const scope = globalThis as any;
scope.window = scope;
(0, eval)(readFileSync(join(lessonsDirectory, "three.min.js"), "utf8"));
(0, eval)(readFileSync(join(lessonsDirectory, "lesson-live.js"), "utf8"));
const THREE = scope.THREE;
const Parts = scope.LessonParts;

export interface HeadlessReport {
  beats: number;
  statementsRun: number;
  statementsSkipped: number;
  skippedReasons: string[];
  parts: number;
  triangles: number;
  floatingParts: string[];
  escapingParts: string[];
  glassEnclosures: string[];
  motionParts: string[];
  sculptMs: number[];
  cutaways: number;
  fitsPanelAtAspects: Record<string, boolean>;
  fillFractionAtAspects: Record<string, number>;
  sceneRadius: number;
  solidFillAtAspects: Record<string, { limiting: number; other: number; widthFraction: number; heightFraction: number }>;
  flowSphereMarkers: number;
  jetDensity: { casingSegments: number; minRadialSegments: number; struts: number; bladeRows: number };
  contrast: { ratio: number; lightest: number; darkest: number };
  labelDots: { text: string; owned: boolean; hitKind: string | null; namedKind: string | null }[];
}

export function checkProgram(programText: string): HeadlessReport {
  const scene = new THREE.Scene();
  const world = Parts.createWorld(scene); // synchronous cuts: the result is what the deferred cuts converge to
  let beats = 0;
  const labelRequests: { object: any; text: string }[] = [];
  const hooks = { say() { beats += 1; }, photo() {}, label(object: any, text: string) { labelRequests.push({ object, text }); }, highlight() {}, view() {} };
  const built = scope.LessonApi.create({ scene, world, hooks });
  const sandbox = scope.LessonSandbox.create({ api: built.api });
  const scanner = scope.LessonScanner.create();
  let run = 0;
  const skippedReasons: string[] = [];
  Parts.cutawayLog.length = 0;
  Parts.sculptLog.length = 0;
  for (const statement of [...scanner.push(programText), ...scanner.finish()]) {
    const outcome = sandbox.run(statement);
    if (outcome.ok) run += 1;
    else skippedReasons.push(`${outcome.error}  <-  ${statement.slice(0, 80)}`);
    world.checkHousings();
    Parts.finishSculptRefinements(); // the dense organ builds swap in a few ms a frame in the page; here they finish at once
  }
  Parts.createOcclusionBaker(world).finish(); // the contact darkening bakes in the page a few ms a frame once the scene settles
  const floating = Parts.floatingParts(world.parts).map((part: any) => part.userData.kind);
  const box = world.frameBounds();
  const fitsPanelAtAspects: Record<string, boolean> = {};
  const fillFractionAtAspects: Record<string, number> = {};
  const solidFillAtAspects: HeadlessReport["solidFillAtAspects"] = {};
  let labelDots: HeadlessReport["labelDots"] = [];
  // The page's own camera: orthographic, from the hero direction, framed on the solids at 0.8 of the limiting axis.
  const frustumHalfHeight = Parts.ORTHOGRAPHIC_FRUSTUM_HEIGHT / 2;
  for (const aspect of [0.7, 1, 1.56, 2.4]) {
    const camera = new THREE.OrthographicCamera(-frustumHalfHeight * aspect, frustumHalfHeight * aspect, frustumHalfHeight, -frustumHalfHeight, 0.1, 300);
    const fit = Parts.fitOrthographic(world.framePoints(), { aspect, direction: Parts.HERO_VIEW_DIRECTION, fill: 0.8 });
    camera.zoom = fit.zoom; camera.position.copy(fit.position); camera.lookAt(fit.target); camera.updateMatrixWorld(true); camera.updateProjectionMatrix();
    const solids = Parts.solidPartsOf(world.parts);
    const projected = Parts.projectedBounds(solids, camera);
    fillFractionAtAspects[String(aspect)] = Math.round(Parts.fillFraction(solids, camera) * 100) / 100;
    solidFillAtAspects[String(aspect)] = Parts.solidFill(world.parts, camera);
    if (aspect === 1.56) {
      const entries = labelRequests.map((request) => {
        const projectedLabel = new THREE.Vector3();
        request.object.getWorldPosition(projectedLabel);
        projectedLabel.project(camera);
        return { text: request.text, object: request.object, ndcX: projectedLabel.x, ndcY: projectedLabel.y };
      });
      labelDots = Parts.labelDotOwnership(entries, camera, world.parts);
    }
    fitsPanelAtAspects[String(aspect)] = Math.abs(projected.minX) <= 0.9 && Math.abs(projected.maxX) <= 0.9 && Math.abs(projected.minY) <= 0.9 && Math.abs(projected.maxY) <= 0.9;
  }
  return {
    beats, statementsRun: run, statementsSkipped: skippedReasons.length, skippedReasons,
    parts: world.parts.length, triangles: Parts.triangleCount(world.parts), floatingParts: floating,
    escapingParts: Parts.escapingParts(world.parts).map((part: any) => part.userData.kind),
    glassEnclosures: Parts.glassEnclosures(world.parts).map((part: any) => part.userData.kind),
    motionParts: Parts.motionParts(world),
    sculptMs: Parts.sculptLog.filter((entry: any) => !entry.refined).map((entry: any) => entry.ms),
    cutaways: Parts.cutawayLog.length, fitsPanelAtAspects, fillFractionAtAspects, solidFillAtAspects, flowSphereMarkers: Parts.flowSphereMarkers(scene), jetDensity: Parts.jetDensity(world.parts), contrast: Parts.contrastProbe(world.parts), labelDots, sceneRadius: box.getSize(new THREE.Vector3()).length() / 2,
  };
}

if (import.meta.main) {
  for (const path of Bun.argv.slice(2)) {
    const report = checkProgram(readFileSync(path, "utf8"));
    console.log(path.split("/").pop(), JSON.stringify({ ...report, skippedReasons: report.skippedReasons.slice(0, 3) }));
  }
}
