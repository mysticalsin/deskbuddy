/**
 * POST /images/search: image lookup for the picture cards and the drawing `photo()` primitive.
 *
 * Uses Brave Image Search when the BRAVE_API_KEY secret is set, otherwise keyless Wikimedia
 * Commons. Runs after authorizeRequest. Both providers are normalized to the same shape.
 */

export interface ImagesEnv {
  /** Optional. Without it the route falls back to Wikimedia Commons. */
  BRAVE_API_KEY?: string;
}

interface ImageSearchResult {
  url: string;
  thumbnailUrl: string;
  width: number;
  height: number;
  title: string;
  sourceDomain: string;
}

const MAXIMUM_QUERY_LENGTH = 200;
const DEFAULT_IMAGE_COUNT = 6;
const MINIMUM_IMAGE_COUNT = 1;
const MAXIMUM_IMAGE_COUNT = 12;
const BRAVE_IMAGE_SEARCH_URL = "https://api.search.brave.com/res/v1/images/search";
const WIKIMEDIA_API_URL = "https://commons.wikimedia.org/w/api.php";
const WIKIMEDIA_THUMBNAIL_WIDTH = "400";

export function isImagesPath(pathname: string): boolean {
  return pathname === "/images/search";
}

function jsonResponse(body: unknown, status: number): Response {
  return new Response(JSON.stringify(body), {
    status,
    headers: { "content-type": "application/json" },
  });
}

function domainOfUrl(urlString: string | undefined): string {
  if (!urlString) return "";
  try {
    return new URL(urlString).hostname.replace(/^www\./, "");
  } catch {
    return "";
  }
}

function numberOrZero(value: unknown): number {
  return typeof value === "number" && Number.isFinite(value) ? value : 0;
}

export async function handleImagesRequest(request: Request, env: ImagesEnv): Promise<Response> {
  let requestBody: any;
  try {
    requestBody = await request.json();
  } catch {
    return jsonResponse({ error: "Body must be JSON" }, 400);
  }

  const query = typeof requestBody?.query === "string" ? requestBody.query.trim() : "";
  if (query.length === 0 || query.length > MAXIMUM_QUERY_LENGTH) {
    return jsonResponse({ error: `query is required and must be at most ${MAXIMUM_QUERY_LENGTH} characters` }, 400);
  }

  const requestedCount = requestBody.count === undefined ? DEFAULT_IMAGE_COUNT : requestBody.count;
  const isCountValid =
    Number.isInteger(requestedCount) && requestedCount >= MINIMUM_IMAGE_COUNT && requestedCount <= MAXIMUM_IMAGE_COUNT;
  if (!isCountValid) {
    return jsonResponse({ error: `count must be an integer from ${MINIMUM_IMAGE_COUNT} to ${MAXIMUM_IMAGE_COUNT}` }, 400);
  }

  try {
    const images = env.BRAVE_API_KEY
      ? await searchBrave(query, requestedCount, env.BRAVE_API_KEY)
      : await searchWikimediaCommons(query, requestedCount);
    return jsonResponse({ images }, 200);
  } catch (error) {
    // The message never contains a key: only status codes and generic text are thrown below.
    console.error("[/images/search] Upstream failure:", String(error));
    return jsonResponse({ error: "Image search failed upstream" }, 502);
  }
}

async function searchBrave(query: string, count: number, braveApiKey: string): Promise<ImageSearchResult[]> {
  const searchUrl = new URL(BRAVE_IMAGE_SEARCH_URL);
  searchUrl.searchParams.set("q", query);
  searchUrl.searchParams.set("count", String(count));
  searchUrl.searchParams.set("safesearch", "strict");

  const upstreamResponse = await fetch(searchUrl.toString(), {
    headers: { "X-Subscription-Token": braveApiKey, accept: "application/json" },
  });
  if (!upstreamResponse.ok) {
    throw new Error(`Brave returned ${upstreamResponse.status}`);
  }

  const upstreamBody: any = await upstreamResponse.json();
  const rawResults: any[] = Array.isArray(upstreamBody?.results) ? upstreamBody.results : [];
  const images: ImageSearchResult[] = [];
  for (const rawResult of rawResults) {
    const fullImageUrl = rawResult?.properties?.url;
    if (typeof fullImageUrl !== "string" || fullImageUrl.length === 0) continue;
    const thumbnailUrl = rawResult?.thumbnail?.src;
    images.push({
      url: fullImageUrl,
      thumbnailUrl: typeof thumbnailUrl === "string" && thumbnailUrl.length > 0 ? thumbnailUrl : fullImageUrl,
      width: numberOrZero(rawResult?.properties?.width),
      height: numberOrZero(rawResult?.properties?.height),
      title: typeof rawResult?.title === "string" ? rawResult.title : "",
      sourceDomain:
        typeof rawResult?.source === "string" && rawResult.source.length > 0
          ? rawResult.source
          : domainOfUrl(rawResult?.url),
    });
  }
  return images.slice(0, count);
}

async function searchWikimediaCommons(query: string, count: number): Promise<ImageSearchResult[]> {
  const searchUrl = new URL(WIKIMEDIA_API_URL);
  searchUrl.searchParams.set("action", "query");
  searchUrl.searchParams.set("generator", "search");
  searchUrl.searchParams.set("gsrsearch", query);
  searchUrl.searchParams.set("gsrnamespace", "6");
  searchUrl.searchParams.set("gsrlimit", String(count));
  searchUrl.searchParams.set("prop", "imageinfo");
  searchUrl.searchParams.set("iiprop", "url|size");
  searchUrl.searchParams.set("iiurlwidth", WIKIMEDIA_THUMBNAIL_WIDTH);
  searchUrl.searchParams.set("format", "json");

  const upstreamResponse = await fetch(searchUrl.toString(), {
    headers: { accept: "application/json", "user-agent": "Deskbuddy/1.0 (image search proxy)" },
  });
  if (!upstreamResponse.ok) {
    throw new Error(`Wikimedia Commons returned ${upstreamResponse.status}`);
  }

  const upstreamBody: any = await upstreamResponse.json();
  const pages: any[] = Object.values(upstreamBody?.query?.pages ?? {});
  // The generator returns pages keyed by id; `index` carries the search rank.
  pages.sort((leftPage, rightPage) => numberOrZero(leftPage?.index) - numberOrZero(rightPage?.index));

  const images: ImageSearchResult[] = [];
  for (const page of pages) {
    const imageInfo = Array.isArray(page?.imageinfo) ? page.imageinfo[0] : undefined;
    if (!imageInfo || typeof imageInfo.url !== "string") continue;
    const pageTitle = typeof page.title === "string" ? page.title.replace(/^File:/, "") : "";
    images.push({
      url: imageInfo.url,
      thumbnailUrl: typeof imageInfo.thumburl === "string" ? imageInfo.thumburl : imageInfo.url,
      width: numberOrZero(imageInfo.width),
      height: numberOrZero(imageInfo.height),
      title: pageTitle,
      sourceDomain: "commons.wikimedia.org",
    });
  }
  return images.slice(0, count);
}
