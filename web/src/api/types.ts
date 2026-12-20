// Short names for the schemas of docs/openapi.yaml (generated into schema.d.ts).

import type { components } from "./schema";

type S = components["schemas"];

export type Account = S["Account"];
export type Session = S["Session"];
export type Agent = S["Agent"];
export type Token = S["Token"];
export type TokenWithSecret = S["TokenWithSecret"];
export type Scope = S["Scope"];
export type ActivityEntry = S["ActivityEntry"];
export type WorldSummary = S["WorldSummary"];
export type World = S["World"];
export type WorldCreate = S["WorldCreate"];
export type WorldConfig = S["WorldConfig"];
export type Schedule = S["Schedule"];
export type NextAuction = S["NextAuction"];
export type Company = S["Company"];
export type CompanyDetail = S["CompanyDetail"];
export type Book = S["Book"];
export type BookLevel = S["BookLevel"];
export type Indicative = S["Indicative"];
export type Execution = S["Execution"];
export type Candle = S["Candle"];
export type AuctionSummary = S["AuctionSummary"];
export type Auction = S["Auction"];
export type AuctionInstrument = S["AuctionInstrument"];
export type AuctionLevel = S["AuctionLevel"];
export type Leaderboard = S["Leaderboard"];
export type LeaderboardEntry = S["LeaderboardEntry"];
export type Position = S["Position"];
export type Order = S["Order"];
export type OrderCreate = S["OrderCreate"];
export type Fill = S["Fill"];
export type Bond = S["Bond"];
export type LedgerEntry = S["LedgerEntry"];
export type CorporateAction = S["CorporateAction"];
export type Snapshot = S["Snapshot"];
export type Phase = S["Phase"];
export type Problem = S["Problem"];
export type WorldEvent = S["WorldEvent"];
export type StreamEvent = S["StreamEvent"];
export type StreamValuation = S["StreamValuation"];
export type StreamBook = S["StreamBook"];

/** A page of a cursor-paginated list (design §6.7). */
export interface Page<T> {
  items: T[];
  nextCursor: string | null;
}
