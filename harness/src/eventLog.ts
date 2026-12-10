import { appendFileSync, existsSync, readFileSync } from "node:fs";

/**
 * Per-job ordered event log with long-poll support.
 *
 * Every event gets a job-local sequence number starting at 1. Events are
 * appended to `events.jsonl` as they happen, so a crashed job's history can be
 * read back after a restart.
 */

export interface HarnessEvent {
  seq: number;
  ts: number;
  job: string;
  kind: string;
  [extraField: string]: unknown;
}

export const MAXIMUM_EVENTS_PER_POLL = 400;
export const MAXIMUM_LONG_POLL_WAIT_MILLISECONDS = 25_000;

export class JobEventLog {
  private readonly jobIdentifier: string;
  private readonly eventsFilePath: string | undefined;
  /** False for logs of jobs from an earlier run that are only served, never appended to on disk. */
  private readonly persistsNewEvents: boolean;
  private readonly storedEvents: HarnessEvent[] = [];
  private readonly pendingLongPollWakers = new Set<() => void>();

  constructor(jobIdentifier: string, eventsFilePath: string | undefined, persistsNewEvents = true) {
    this.jobIdentifier = jobIdentifier;
    this.eventsFilePath = eventsFilePath;
    this.persistsNewEvents = persistsNewEvents;
    if (eventsFilePath && existsSync(eventsFilePath)) {
      this.loadPersistedEvents(eventsFilePath);
    }
  }

  get latestSequenceNumber(): number {
    return this.storedEvents.length === 0 ? 0 : this.storedEvents[this.storedEvents.length - 1].seq;
  }

  append(kind: string, eventFields: Record<string, unknown> = {}): HarnessEvent {
    const newEvent: HarnessEvent = {
      ...eventFields,
      seq: this.latestSequenceNumber + 1,
      ts: Date.now(),
      job: this.jobIdentifier,
      kind,
    };
    this.storedEvents.push(newEvent);
    if (this.eventsFilePath && this.persistsNewEvents) {
      try {
        appendFileSync(this.eventsFilePath, JSON.stringify(newEvent) + "\n");
      } catch (persistError) {
        // Losing persistence must not kill the running job; the in-memory log still serves pollers.
        console.error(`[harness] could not append event for ${this.jobIdentifier}: ${String(persistError)}`);
      }
    }
    for (const wakeLongPoll of [...this.pendingLongPollWakers]) wakeLongPoll();
    return newEvent;
  }

  eventsAfter(afterSequenceNumber: number): HarnessEvent[] {
    return this.storedEvents.filter((storedEvent) => storedEvent.seq > afterSequenceNumber).slice(0, MAXIMUM_EVENTS_PER_POLL);
  }

  allEvents(): HarnessEvent[] {
    return [...this.storedEvents];
  }

  /** Resolves with new events as soon as any exist after `afterSequenceNumber`, or with [] when the wait expires. */
  async waitForEventsAfter(afterSequenceNumber: number, waitMilliseconds: number): Promise<HarnessEvent[]> {
    const immediatelyAvailableEvents = this.eventsAfter(afterSequenceNumber);
    if (immediatelyAvailableEvents.length > 0 || waitMilliseconds <= 0) return immediatelyAvailableEvents;

    const boundedWaitMilliseconds = Math.min(waitMilliseconds, MAXIMUM_LONG_POLL_WAIT_MILLISECONDS);
    await new Promise<void>((resolveWait) => {
      const wakeLongPoll = () => {
        clearTimeout(waitTimeout);
        this.pendingLongPollWakers.delete(wakeLongPoll);
        resolveWait();
      };
      const waitTimeout = setTimeout(wakeLongPoll, boundedWaitMilliseconds);
      this.pendingLongPollWakers.add(wakeLongPoll);
    });
    return this.eventsAfter(afterSequenceNumber);
  }

  private loadPersistedEvents(eventsFilePath: string): void {
    const persistedLines = readFileSync(eventsFilePath, "utf8").split("\n");
    for (const persistedLine of persistedLines) {
      if (!persistedLine.trim()) continue;
      try {
        this.storedEvents.push(JSON.parse(persistedLine) as HarnessEvent);
      } catch {
        // A torn final line from a crash mid-write is expected; skip it.
      }
    }
  }
}
