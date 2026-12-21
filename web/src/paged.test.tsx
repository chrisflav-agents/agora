// @vitest-environment jsdom
import { act, cleanup, renderHook, waitFor } from "@testing-library/react";
import { afterEach, describe, expect, it } from "vitest";
import type { ApiResult } from "./api/client";
import type { Page } from "./api/types";
import { clearCache } from "./data";
import { usePaged } from "./paged";

afterEach(() => {
  cleanup();
  clearCache();
});

interface Pending {
  cursor: string | undefined;
  signal: AbortSignal | undefined;
  resolve: (p: Page<number>) => void;
}

function controlledLoader() {
  const pending: Pending[] = [];
  const load = (cursor: string | undefined, signal?: AbortSignal) =>
    new Promise<ApiResult<Page<number>>>((resolve) => {
      pending.push({ cursor, signal, resolve: (p) => resolve({ data: p, seq: null }) });
    });
  return { pending, load };
}

describe("usePaged", () => {
  it("ignores and aborts a 'load more' that a reload overtook", async () => {
    const { pending, load } = controlledLoader();
    const { result } = renderHook(() => usePaged<number>("/list", load));
    await act(async () => pending.shift()!.resolve({ items: [1, 2], nextCursor: "c2" }));
    expect(result.current.items).toEqual([1, 2]);

    act(() => result.current.loadMore());
    const stale = pending.shift()!;
    expect(stale.cursor).toBe("c2");
    act(() => result.current.reload());
    expect(stale.signal?.aborted).toBe(true);

    // the old page arrives after the reload; the fresh first page then replaces everything
    await act(async () => stale.resolve({ items: [3, 4], nextCursor: null }));
    await act(async () => pending.shift()!.resolve({ items: [0, 1, 2], nextCursor: "c3" }));
    await waitFor(() => expect(result.current.items).toEqual([0, 1, 2]));
    expect(result.current.busy).toBe(false);
    expect(result.current.hasMore).toBe(true);
  });

  it("appends further pages in order", async () => {
    const { pending, load } = controlledLoader();
    const { result } = renderHook(() => usePaged<number>("/list2", load));
    await act(async () => pending.shift()!.resolve({ items: [1], nextCursor: "c1" }));
    act(() => result.current.loadMore());
    act(() => result.current.loadMore()); // a second click while busy asks for nothing
    expect(pending).toHaveLength(1);
    await act(async () => pending.shift()!.resolve({ items: [2], nextCursor: null }));
    expect(result.current.items).toEqual([1, 2]);
    expect(result.current.hasMore).toBe(false);
  });
});
