import { expect, test, beforeEach } from "bun:test";
import worker from "../src/index.ts";

const baseEnv = {
  APP_TOKEN: "secret-token",
  ANTHROPIC_API_KEY: "k",
  ELEVENLABS_API_KEY: "k",
  ELEVENLABS_VOICE_ID: "v",
  ASSEMBLYAI_API_KEY: "k",
  OPENAI_API_KEY: "k",
};
const braveEnv = { ...baseEnv, BRAVE_API_KEY: "brave-secret" };

type CapturedUpstreamCall = { url: string; init: RequestInit };
let capturedUpstreamCalls: CapturedUpstreamCall[] = [];
let nextUpstreamResponse: () => Response;

const jsonResponse = (body: unknown, status = 200) =>
  new Response(JSON.stringify(body), { status, headers: { "content-type": "application/json" } });

const braveResults = (resultCount: number) => ({
  results: Array.from({ length: resultCount }, (_, resultIndex) => ({
    title: `Result ${resultIndex}`,
    url: `https://www.example${resultIndex}.com/page`,
    source: `example${resultIndex}.com`,
    thumbnail: { src: `https://imgs.search.brave.com/thumb${resultIndex}.jpg`, width: 500, height: 300 },
    properties: { url: `https://cdn.example${resultIndex}.com/full${resultIndex}.jpg`, width: 2000, height: 1200 },
  })),
});

const wikimediaResponse = {
  query: {
    pages: {
      "222": {
        title: "File:Second.jpg",
        index: 2,
        imageinfo: [{ thumburl: "https://upload.wikimedia.org/thumb/second.jpg", thumbwidth: 400, thumbheight: 300, url: "https://upload.wikimedia.org/second.jpg", width: 1600, height: 1200, descriptionurl: "https://commons.wikimedia.org/wiki/File:Second.jpg" }],
      },
      "111": {
        title: "File:First.jpg",
        index: 1,
        imageinfo: [{ thumburl: "https://upload.wikimedia.org/thumb/first.jpg", thumbwidth: 400, thumbheight: 267, url: "https://upload.wikimedia.org/first.jpg", width: 3000, height: 2000, descriptionurl: "https://commons.wikimedia.org/wiki/File:First.jpg" }],
      },
      "333": { title: "File:NoInfo.jpg", index: 3 },
    },
  },
};

beforeEach(() => {
  capturedUpstreamCalls = [];
  nextUpstreamResponse = () => jsonResponse(braveResults(3));
  globalThis.fetch = (async (input: any, init: RequestInit = {}) => {
    capturedUpstreamCalls.push({ url: String(input), init });
    return nextUpstreamResponse();
  }) as any;
});

const postImages = (body: unknown, headers: Record<string, string> = { "x-app-token": "secret-token" }) =>
  new Request("https://w.example/images/search", {
    method: "POST",
    headers: { "content-type": "application/json", ...headers },
    body: typeof body === "string" ? body : JSON.stringify(body),
  });

test("images: rejects a missing token without calling upstream", async () => {
  const response = await worker.fetch(postImages({ query: "cat" }, {}), braveEnv as any);
  expect(response.status).toBe(401);
  expect(capturedUpstreamCalls.length).toBe(0);
});

test("images: rejects invalid bodies with 400", async () => {
  const invalidBodies: unknown[] = [
    "not json",
    {},
    { query: "" },
    { query: "   " },
    { query: 42 },
    { query: "x".repeat(201) },
    { query: "cat", count: 0 },
    { query: "cat", count: 13 },
    { query: "cat", count: 2.5 },
    { query: "cat", count: "3" },
  ];
  for (const invalidBody of invalidBodies) {
    const response = await worker.fetch(postImages(invalidBody), braveEnv as any);
    expect(response.status).toBe(400);
  }
  expect(capturedUpstreamCalls.length).toBe(0);
});

test("images: accepts a 200 character query", async () => {
  const response = await worker.fetch(postImages({ query: "x".repeat(200) }), braveEnv as any);
  expect(response.status).toBe(200);
});

test("images: uses Brave with the subscription token and maps results", async () => {
  const response = await worker.fetch(postImages({ query: "golden gate bridge", count: 2 }), braveEnv as any);
  expect(response.status).toBe(200);
  const payload: any = await response.json();
  expect(payload.images.length).toBe(2);
  expect(payload.images[0]).toEqual({
    url: "https://cdn.example0.com/full0.jpg",
    thumbnailUrl: "https://imgs.search.brave.com/thumb0.jpg",
    width: 2000,
    height: 1200,
    title: "Result 0",
    sourceDomain: "example0.com",
  });

  const call = capturedUpstreamCalls[0];
  const upstreamUrl = new URL(call.url);
  expect(upstreamUrl.origin + upstreamUrl.pathname).toBe("https://api.search.brave.com/res/v1/images/search");
  expect(upstreamUrl.searchParams.get("q")).toBe("golden gate bridge");
  expect(upstreamUrl.searchParams.get("count")).toBe("2");
  expect((call.init.headers as Record<string, string>)["X-Subscription-Token"]).toBe("brave-secret");
});

test("images: defaults the count to 6", async () => {
  nextUpstreamResponse = () => jsonResponse(braveResults(10));
  const response = await worker.fetch(postImages({ query: "cat" }), braveEnv as any);
  const payload: any = await response.json();
  expect(new URL(capturedUpstreamCalls[0].url).searchParams.get("count")).toBe("6");
  expect(payload.images.length).toBe(6);
});

test("images: derives the source domain from the page url when Brave omits source", async () => {
  nextUpstreamResponse = () =>
    jsonResponse({ results: [{ title: "T", url: "https://www.example.org/a/b", thumbnail: { src: "https://t/1.jpg" }, properties: { url: "https://i/1.jpg" } }] });
  const response = await worker.fetch(postImages({ query: "cat" }), braveEnv as any);
  const payload: any = await response.json();
  expect(payload.images[0].sourceDomain).toBe("example.org");
});

test("images: skips Brave results that have no image url", async () => {
  nextUpstreamResponse = () => jsonResponse({ results: [{ title: "broken" }, ...braveResults(1).results] });
  const response = await worker.fetch(postImages({ query: "cat" }), braveEnv as any);
  const payload: any = await response.json();
  expect(payload.images.length).toBe(1);
});

test("images: falls back to keyless Wikimedia Commons without a Brave key", async () => {
  nextUpstreamResponse = () => jsonResponse(wikimediaResponse);
  const response = await worker.fetch(postImages({ query: "mona lisa", count: 5 }), baseEnv as any);
  expect(response.status).toBe(200);
  const payload: any = await response.json();

  expect(payload.images.map((image: any) => image.title)).toEqual(["First.jpg", "Second.jpg"]);
  expect(payload.images[0]).toEqual({
    url: "https://upload.wikimedia.org/first.jpg",
    thumbnailUrl: "https://upload.wikimedia.org/thumb/first.jpg",
    width: 3000,
    height: 2000,
    title: "First.jpg",
    sourceDomain: "commons.wikimedia.org",
  });

  const call = capturedUpstreamCalls[0];
  const upstreamUrl = new URL(call.url);
  expect(upstreamUrl.origin + upstreamUrl.pathname).toBe("https://commons.wikimedia.org/w/api.php");
  expect(upstreamUrl.searchParams.get("action")).toBe("query");
  expect(upstreamUrl.searchParams.get("generator")).toBe("search");
  expect(upstreamUrl.searchParams.get("gsrsearch")).toBe("mona lisa");
  expect(upstreamUrl.searchParams.get("gsrnamespace")).toBe("6");
  expect(upstreamUrl.searchParams.get("gsrlimit")).toBe("5");
  expect(upstreamUrl.searchParams.get("iiprop")).toBe("url|size");
  expect(upstreamUrl.searchParams.get("iiurlwidth")).toBe("400");
  expect(upstreamUrl.searchParams.get("format")).toBe("json");
});

test("images: Wikimedia with no matches returns an empty list", async () => {
  nextUpstreamResponse = () => jsonResponse({ batchcomplete: "" });
  const response = await worker.fetch(postImages({ query: "zzzz" }), baseEnv as any);
  expect(response.status).toBe(200);
  expect(await response.json()).toEqual({ images: [] });
});

test("images: Brave upstream error becomes 502 {error}", async () => {
  nextUpstreamResponse = () => new Response("rate limited", { status: 429 });
  const response = await worker.fetch(postImages({ query: "cat" }), braveEnv as any);
  expect(response.status).toBe(502);
  const payload: any = await response.json();
  expect(typeof payload.error).toBe("string");
});

test("images: Wikimedia upstream error becomes 502 {error}", async () => {
  nextUpstreamResponse = () => new Response("down", { status: 503 });
  const response = await worker.fetch(postImages({ query: "cat" }), baseEnv as any);
  expect(response.status).toBe(502);
});

test("images: a network failure becomes 502 {error}", async () => {
  globalThis.fetch = (async () => {
    throw new Error("network down");
  }) as any;
  const response = await worker.fetch(postImages({ query: "cat" }), baseEnv as any);
  expect(response.status).toBe(502);
  expect(typeof ((await response.json()) as any).error).toBe("string");
});
