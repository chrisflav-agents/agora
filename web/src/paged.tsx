// Cursor-paginated lists (design §6.7): the first page through the cache, further pages on
// "load more".

import { useCallback, useState, type ReactNode } from "react";
import type { ApiResult } from "./api/client";
import type { Page } from "./api/types";
import { ErrorBox, Load, MoreButton } from "./components";
import { useResource, type Resource } from "./data";

export interface Paged<T> {
  first: Resource<Page<T>>;
  items: T[] | undefined;
  hasMore: boolean;
  busy: boolean;
  error: unknown;
  loadMore: () => void;
  reload: () => void;
}

export function usePaged<T>(key: string, load: (cursor: string | undefined, signal?: AbortSignal) => Promise<ApiResult<Page<T>>>): Paged<T> {
  const first = useResource<Page<T>>(key, (signal) => load(undefined, signal));
  const [more, setMore] = useState<{ key: string; items: T[]; cursor: string | null; busy: boolean; error: unknown }>({
    key,
    items: [],
    cursor: null,
    busy: false,
    error: undefined,
  });
  const extra = more.key === key ? more : { key, items: [], cursor: null, busy: false, error: undefined };
  const cursor = extra.items.length > 0 ? extra.cursor : (first.data?.nextCursor ?? null);
  const loadMore = () => {
    if (!cursor) return;
    setMore({ ...extra, busy: true, error: undefined });
    load(cursor).then(
      (r) => setMore({ key, items: [...extra.items, ...r.data.items], cursor: r.data.nextCursor, busy: false, error: undefined }),
      (e: unknown) => setMore({ ...extra, busy: false, error: e }),
    );
  };
  const reloadFirst = first.reload;
  const reload = useCallback(() => {
    setMore({ key, items: [], cursor: null, busy: false, error: undefined });
    reloadFirst();
  }, [key, reloadFirst]);
  return {
    first,
    items: first.data ? [...first.data.items, ...extra.items] : undefined,
    hasMore: cursor !== null,
    busy: extra.busy,
    error: extra.error,
    loadMore,
    reload,
  };
}

/** Renders a paged list with loading, error, empty and "load more" states. */
export function PagedView<T>({ p, empty, children }: { p: Paged<T>; empty: string; children: (items: T[]) => ReactNode }) {
  return (
    <Load r={p.first}>
      {() =>
        p.items && p.items.length > 0 ? (
          <>
            {children(p.items)}
            {p.error ? <ErrorBox error={p.error} /> : null}
            {p.hasMore ? <MoreButton onClick={p.loadMore} busy={p.busy} /> : null}
          </>
        ) : (
          <p className="muted">{empty}</p>
        )
      }
    </Load>
  );
}
