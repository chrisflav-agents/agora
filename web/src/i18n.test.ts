import { describe, expect, it } from "vitest";
import { ApiError } from "./api/client";
import type { components } from "./api/schema";
import { detectLanguage, hasMessage, makeI18n, translate } from "./i18n";
import { de, en } from "./messages";

type S = components["schemas"];

/** All values of an enum of the API, checked to be complete by the compiler. */
function all<T extends string>() {
  return <const A extends readonly T[]>(values: A & ([Exclude<T, A[number]>] extends [never] ? unknown : "missing values")) => values;
}

// Every enum the UI shows through `useEnum` (prefix → the values of the schema).
const enums: Record<string, readonly string[]> = {
  phase: all<S["Phase"]>()(["closed", "callAuction", "openingAuction", "continuous", "closingAuction", "volatilityAuction", "halted"]),
  worldStatus: all<S["WorldStatus"]>()(["scheduled", "open", "ended"]),
  mode: all<S["MatchingMode"]>()(["call", "continuous"]),
  companyStatus: all<S["CompanyStatus"]>()(["active", "liquidated"]),
  accountStatus: all<S["AccountStatus"]>()(["pending", "active", "disabled"]),
  holderKind: all<S["HolderKind"]>()(["company", "house", "bank"]),
  scope: all<S["Scope"]>()(["read", "trade", "clock"]),
  side: all<S["Side"]>()(["buy", "sell"]),
  role: all<S["Account"]["role"]>()(["user", "admin"]),
  clockMode: all<S["ClockConfig"]["mode"]>()(["wall", "scaled", "manual"]),
  auctionKind: all<S["AuctionSummary"]["kind"]>()(["call", "opening", "closing", "volatility"]),
  executionKind: all<S["Execution"]["kind"]>()(["auction", "continuous"]),
  orderType: all<S["Order"]["type"]>()(["limit", "market"]),
  orderStatus: all<S["Order"]["status"]>()(["pending", "open", "filled", "cancelled", "expired"]),
  tif: all<S["Order"]["timeInForce"]>()(["gtc", "day", "ioc"]),
  cancelReason: all<NonNullable<S["Order"]["cancelReason"]>>()(["user", "expired", "ioc", "selfTrade", "halt", "freeze", "liquidation", "seasonEnd"]),
  bondStatus: all<S["Bond"]["status"]>()(["active", "matured", "redeemedEarly", "liquidated"]),
  ledgerReason: all<S["LedgerEntry"]["reason"]>()([
    "foundingGrant",
    "buy",
    "sell",
    "tradeFee",
    "issueFee",
    "orderFee",
    "dividendPaid",
    "dividendReceived",
    "dividendTax",
    "bondBought",
    "bondMatured",
    "bondRedeemedEarly",
    "liquidationDistribution",
  ]),
  corporateAction: all<S["CorporateAction"]["kind"]>()(["dividend", "issue", "retirement", "liquidation"]),
  actionStatus: all<S["CorporateAction"]["status"]>()(["declared", "done"]),
  adminAction: all<S["CompanyDetail"]["adminActions"][number]["action"]>()(["halt", "resume", "freeze", "unfreeze", "disqualify"]),
};

// The error codes of design §6.6 that a person using the UI can run into.
const uiErrorCodes = [
  "invalid_request",
  "unauthenticated",
  "forbidden",
  "csrf_failed",
  "account_pending",
  "not_found",
  "handle_taken",
  "world_id_taken",
  "agent_limit",
  "token_limit",
  "sandbox_limit",
  "invalid_config",
  "clock_not_manual",
  "rate_limited",
  "unavailable",
  "internal",
];

// The refusals of the OIDC callback (`/login?error=…`, openapi.yaml).
const oidcErrors = ["oidc_failed", "oidc_denied", "registration_closed", "account_pending", "account_disabled", "identity_in_use"];

const placeholders = (s: string) => [...s.matchAll(/\{(\w+)\}/g)].map((m) => m[1]).sort();

describe("message catalogue", () => {
  it("has every key in both languages, none empty", () => {
    expect(Object.keys(de).sort()).toEqual(Object.keys(en).sort());
    for (const [k, v] of [...Object.entries(en), ...Object.entries(de)]) {
      expect(v.trim(), k).not.toBe("");
    }
  });
  it("uses the same placeholders in both languages", () => {
    for (const k of Object.keys(en) as (keyof typeof en)[]) {
      expect(placeholders(de[k]), k).toEqual(placeholders(en[k]));
    }
  });
  it("names every enum value of the API", () => {
    for (const [prefix, values] of Object.entries(enums)) {
      for (const v of values) expect(hasMessage(`${prefix}.${v}`), `${prefix}.${v}`).toBe(true);
    }
  });
  it("translates the error codes and OIDC refusals", () => {
    for (const c of uiErrorCodes) expect(hasMessage(`error.${c}`), c).toBe(true);
    for (const c of oidcErrors) expect(hasMessage(`oidcError.${c}`), c).toBe(true);
  });
});

describe("translate", () => {
  it("fills placeholders and keeps unknown ones", () => {
    expect(translate("de", "tokens.days", { days: 30 })).toBe("30 Tage");
    expect(translate("en", "tokens.days")).toBe("{days} days");
  });
});

describe("detectLanguage", () => {
  it("takes the first supported preference", () => {
    expect(detectLanguage(["fr-FR", "de-AT", "en"])).toBe("de");
  });
  it("falls back to English", () => {
    expect(detectLanguage(["fr"])).toBe("en");
  });
});

describe("error messages", () => {
  it("maps codes, falls back to the API's detail, then to a generic text", () => {
    const i = makeI18n("de");
    expect(i.error(new ApiError(422, "insufficient_cash", "needs 5"))).toBe("Nicht genug Barmittel.");
    expect(i.error(new ApiError(422, "brand_new_code", "Server says why."))).toBe("Server says why.");
    expect(i.error(new Error("x"))).toBe("Etwas ist schiefgegangen.");
  });
});
