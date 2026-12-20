// @vitest-environment jsdom
import { act, cleanup, render, screen } from "@testing-library/react";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import { api, ApiError } from "./api/client";
import { SessionProvider, sessionRetryMs, useSession } from "./session";

const session = { account: { id: "acc_1" }, csrfToken: "tok", expiresAt: "2027-01-01T00:00:00Z" };

function Status() {
  const { state } = useSession();
  return <p>{state.status}</p>;
}

beforeEach(() => vi.useFakeTimers());
afterEach(() => {
  cleanup();
  vi.useRealTimers();
  vi.restoreAllMocks();
  api.setCsrfToken(null);
});

describe("SessionProvider", () => {
  it("keeps asking after a transient failure instead of logging out", async () => {
    const get = vi
      .spyOn(api, "get")
      .mockRejectedValueOnce(new ApiError(503, "unavailable"))
      .mockRejectedValueOnce(new ApiError(0, "network"))
      .mockResolvedValueOnce({ data: session, seq: null } as never);
    render(
      <SessionProvider>
        <Status />
      </SessionProvider>,
    );
    await act(async () => undefined);
    expect(screen.getByText("loading")).toBeTruthy();
    await act(async () => vi.advanceTimersByTime(sessionRetryMs(0)));
    expect(screen.getByText("loading")).toBeTruthy();
    await act(async () => vi.advanceTimersByTime(sessionRetryMs(1)));
    expect(screen.getByText("authenticated")).toBeTruthy();
    expect(get).toHaveBeenCalledTimes(3);
  });

  it("treats 401 as anonymous", async () => {
    vi.spyOn(api, "get").mockRejectedValueOnce(new ApiError(401, "unauthenticated"));
    render(
      <SessionProvider>
        <Status />
      </SessionProvider>,
    );
    await act(async () => undefined);
    expect(screen.getByText("anonymous")).toBeTruthy();
  });

  it("logs out when the client or a stream reports the session gone", async () => {
    vi.spyOn(api, "get").mockResolvedValueOnce({ data: session, seq: null } as never);
    render(
      <SessionProvider>
        <Status />
      </SessionProvider>,
    );
    await act(async () => undefined);
    expect(screen.getByText("authenticated")).toBeTruthy();
    act(() => api.reportUnauthenticated());
    expect(screen.getByText("anonymous")).toBeTruthy();
  });
});
