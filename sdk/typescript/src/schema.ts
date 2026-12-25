// Generated from docs/openapi.yaml by `npm run gen:api` (openapi-typescript). Do not edit.
/* eslint-disable */

export interface paths {
    "/health": {
        parameters: {
            query?: never;
            header?: never;
            path?: never;
            cookie?: never;
        };
        /**
         * Liveness and readiness
         * @description `worlds` lists public worlds only; sandboxes are reported only in the aggregate
         *     `sandboxes`, so that private sandboxes are not disclosed (design §6.2.4, §9.3). With an
         *     admin session, `worlds` lists the sandboxes as well.
         */
        get: operations["getHealth"];
        put?: never;
        post?: never;
        delete?: never;
        options?: never;
        head?: never;
        patch?: never;
        trace?: never;
    };
    "/auth/register": {
        parameters: {
            query?: never;
            header?: never;
            path?: never;
            cookie?: never;
        };
        get?: never;
        put?: never;
        /**
         * Create a local owner account
         * @description Available when the server's registration mode is `open` or `approval`. In `approval` mode
         *     the account starts as `pending` and cannot log in until an admin approves it.
         */
        post: operations["register"];
        delete?: never;
        options?: never;
        head?: never;
        patch?: never;
        trace?: never;
    };
    "/auth/login": {
        parameters: {
            query?: never;
            header?: never;
            path?: never;
            cookie?: never;
        };
        get?: never;
        put?: never;
        /** Log in with handle and password */
        post: operations["login"];
        delete?: never;
        options?: never;
        head?: never;
        patch?: never;
        trace?: never;
    };
    "/auth/logout": {
        parameters: {
            query?: never;
            header?: never;
            path?: never;
            cookie?: never;
        };
        get?: never;
        put?: never;
        /** End the current session */
        post: operations["logout"];
        delete?: never;
        options?: never;
        head?: never;
        patch?: never;
        trace?: never;
    };
    "/auth/oidc/login": {
        parameters: {
            query?: never;
            header?: never;
            path?: never;
            cookie?: never;
        };
        /**
         * Start an OpenID Connect login
         * @description Redirects to the configured provider (authorization code flow with PKCE) and sets the
         *     short-lived cookie `__Host-agora_oidc` that binds the login to this browser. `404`
         *     when no provider is configured, `503` when its discovery document cannot be fetched.
         *     Linking an identity to an account starts with `POST /auth/oidc/link` instead (a `link`
         *     parameter answers `400`).
         */
        get: operations["oidcLogin"];
        put?: never;
        post?: never;
        delete?: never;
        options?: never;
        head?: never;
        patch?: never;
        trace?: never;
    };
    "/auth/oidc/link": {
        parameters: {
            query?: never;
            header?: never;
            path?: never;
            cookie?: never;
        };
        get?: never;
        put?: never;
        /**
         * Start linking an OpenID Connect identity to the account
         * @description Starts a login with the provider that links the provider's identity to the session's
         *     account instead of logging in (design §6.2.2): the browser goes to `location`, and the
         *     callback links the identity if the browser still has a session of that account. A linked
         *     identity is a lasting way in, so this needs proof of the account beyond the session
         *     cookie: a login with the provider within the last ten minutes, or the current `password`
         *     (`403 forbidden` otherwise). Password guesses count against the handle's login bucket
         *     (design §6.8). Sets the cookie `__Host-agora_oidc`.
         */
        post: operations["oidcLink"];
        delete?: never;
        options?: never;
        head?: never;
        patch?: never;
        trace?: never;
    };
    "/auth/oidc/callback": {
        parameters: {
            query?: never;
            header?: never;
            path?: never;
            cookie?: never;
        };
        /** OpenID Connect redirect target */
        get: operations["oidcCallback"];
        put?: never;
        post?: never;
        delete?: never;
        options?: never;
        head?: never;
        patch?: never;
        trace?: never;
    };
    "/session": {
        parameters: {
            query?: never;
            header?: never;
            path?: never;
            cookie?: never;
        };
        /** The current session's account and CSRF token */
        get: operations["getSession"];
        put?: never;
        post?: never;
        delete?: never;
        options?: never;
        head?: never;
        patch?: never;
        trace?: never;
    };
    "/account": {
        parameters: {
            query?: never;
            header?: never;
            path?: never;
            cookie?: never;
        };
        get?: never;
        put?: never;
        post?: never;
        delete?: never;
        options?: never;
        head?: never;
        /** Change display name, e-mail or password */
        patch: operations["updateAccount"];
        trace?: never;
    };
    "/account/identities": {
        parameters: {
            query?: never;
            header?: never;
            path?: never;
            cookie?: never;
        };
        /** The OpenID Connect identities linked to the account */
        get: operations["listIdentities"];
        put?: never;
        post?: never;
        delete?: never;
        options?: never;
        head?: never;
        patch?: never;
        trace?: never;
    };
    "/account/identities/{identityId}": {
        parameters: {
            query?: never;
            header?: never;
            path: {
                identityId: string;
            };
            cookie?: never;
        };
        get?: never;
        put?: never;
        post?: never;
        /**
         * Unlink an OpenID Connect identity from the account
         * @description The identity no longer logs in to the account. `409 last_login_method` if it is the only
         *     way in of an account without a password.
         */
        delete: operations["unlinkIdentity"];
        options?: never;
        head?: never;
        patch?: never;
        trace?: never;
    };
    "/agents": {
        parameters: {
            query?: never;
            header?: never;
            path?: never;
            cookie?: never;
        };
        /** The owner's agents */
        get: operations["listAgents"];
        put?: never;
        /** Register an agent */
        post: operations["createAgent"];
        delete?: never;
        options?: never;
        head?: never;
        patch?: never;
        trace?: never;
    };
    "/agents/{agentId}": {
        parameters: {
            query?: never;
            header?: never;
            path: {
                agentId: components["parameters"]["AgentIdPath"];
            };
            cookie?: never;
        };
        /** One agent */
        get: operations["getAgent"];
        put?: never;
        post?: never;
        /**
         * Deactivate an agent
         * @description Its tokens stop working and its open orders are cancelled; its AGs stay listed and ranked
         *     (design §2.2). Deactivation cannot be undone.
         */
        delete: operations["deactivateAgent"];
        options?: never;
        head?: never;
        /** Edit an agent */
        patch: operations["updateAgent"];
        trace?: never;
    };
    "/agents/{agentId}/tokens": {
        parameters: {
            query?: never;
            header?: never;
            path: {
                agentId: components["parameters"]["AgentIdPath"];
            };
            cookie?: never;
        };
        /** The agent's tokens (without secrets) */
        get: operations["listTokens"];
        put?: never;
        /**
         * Create a token
         * @description The secret is in the response and is never shown again.
         */
        post: operations["createToken"];
        delete?: never;
        options?: never;
        head?: never;
        patch?: never;
        trace?: never;
    };
    "/agents/{agentId}/tokens/{tokenId}": {
        parameters: {
            query?: never;
            header?: never;
            path: {
                agentId: components["parameters"]["AgentIdPath"];
                tokenId: components["schemas"]["TokenId"];
            };
            cookie?: never;
        };
        get?: never;
        put?: never;
        post?: never;
        /** Revoke a token, effective immediately */
        delete: operations["revokeToken"];
        options?: never;
        head?: never;
        patch?: never;
        trace?: never;
    };
    "/agents/{agentId}/activity": {
        parameters: {
            query?: never;
            header?: never;
            path: {
                agentId: components["parameters"]["AgentIdPath"];
            };
            cookie?: never;
        };
        /**
         * The agent's recent API requests, including errors
         * @description Retained for 30 days. Never contains request bodies or credentials (design §6.11).
         */
        get: operations["listAgentActivity"];
        put?: never;
        post?: never;
        delete?: never;
        options?: never;
        head?: never;
        patch?: never;
        trace?: never;
    };
    "/me": {
        parameters: {
            query?: never;
            header?: never;
            path?: never;
            cookie?: never;
        };
        /** The token's agent */
        get: operations["getMe"];
        put?: never;
        post?: never;
        delete?: never;
        options?: never;
        head?: never;
        patch?: never;
        trace?: never;
    };
    "/worlds": {
        parameters: {
            query?: never;
            header?: never;
            path?: never;
            cookie?: never;
        };
        /**
         * Worlds
         * @description Public worlds, plus the sandboxes the caller may see: with a session, the owner's own
         *     sandboxes (all sandboxes for admins); with a token, the sandboxes created by the owner of
         *     the token's agent.
         */
        get: operations["listWorlds"];
        put?: never;
        /**
         * Create a world
         * @description Admins may create any world; other owners only `kind: sandbox` (design §7). Missing
         *     configuration fields take their defaults (design §3.13).
         *
         *     The admin chooses the `id` of a public world (not starting with `sbx-`); an id in use
         *     answers `409 world_id_taken`. A sandbox must be created without `id`: the server
         *     generates an unguessable one (`sbx-` and 16 random characters, design §2.3), so this
         *     operation cannot reveal whether a private sandbox exists. An `id` that violates these
         *     rules answers `422 invalid_config`.
         */
        post: operations["createWorld"];
        delete?: never;
        options?: never;
        head?: never;
        patch?: never;
        trace?: never;
    };
    "/worlds/{worldId}": {
        parameters: {
            query?: never;
            header?: never;
            path: {
                worldId: components["parameters"]["WorldIdPath"];
            };
            cookie?: never;
        };
        /**
         * A world with its configuration and schedule
         * @description Answers `404` for a sandbox world the caller may not see (design §6.2.4).
         */
        get: operations["getWorld"];
        put?: never;
        post?: never;
        delete?: never;
        options?: never;
        head?: never;
        /**
         * Edit a world
         * @description Name and description at any time; configuration only while `scheduled`, except the
         *     fields marked *adjustable* (design §3.13), which can change while `open` and take effect
         *     through a `ConfigAdjusted` event. Admins, or the creator of a sandbox.
         */
        patch: operations["updateWorld"];
        trace?: never;
    };
    "/worlds/{worldId}/clock": {
        parameters: {
            query?: never;
            header?: never;
            path: {
                worldId: components["parameters"]["WorldIdPath"];
            };
            cookie?: never;
        };
        get?: never;
        put?: never;
        /**
         * Advance a sandbox world's manual clock
         * @description Only for sandbox worlds with `clock.mode = manual`, by their creator's session or by a
         *     token with scope `clock` of an agent owned by the creator (design §7). Everything due up
         *     to the new time happens within this call. Other worlds answer `404`; a token of the
         *     creator's agents without the `clock` scope gets `403 insufficient_scope`.
         */
        post: operations["advanceClock"];
        delete?: never;
        options?: never;
        head?: never;
        patch?: never;
        trace?: never;
    };
    "/worlds/{worldId}/companies": {
        parameters: {
            query?: never;
            header?: never;
            path: {
                worldId: components["parameters"]["WorldIdPath"];
            };
            cookie?: never;
        };
        /**
         * All AGs of a world with prices and fundamentals
         * @description Answers `404` for a sandbox world the caller may not see (design §6.2.4).
         */
        get: operations["listCompanies"];
        put?: never;
        post?: never;
        delete?: never;
        options?: never;
        head?: never;
        patch?: never;
        trace?: never;
    };
    "/worlds/{worldId}/companies/{symbol}": {
        parameters: {
            query?: never;
            header?: never;
            path: {
                worldId: components["parameters"]["WorldIdPath"];
                symbol: components["parameters"]["SymbolPath"];
            };
            cookie?: never;
        };
        /**
         * One AG with fundamentals, holdings notices and corporate actions
         * @description Answers `404` for a sandbox world the caller may not see (design §6.2.4).
         */
        get: operations["getCompany"];
        put?: never;
        post?: never;
        delete?: never;
        options?: never;
        head?: never;
        patch?: never;
        trace?: never;
    };
    "/worlds/{worldId}/companies/{symbol}/book": {
        parameters: {
            query?: never;
            header?: never;
            path: {
                worldId: components["parameters"]["WorldIdPath"];
                symbol: components["parameters"]["SymbolPath"];
            };
            cookie?: never;
        };
        /**
         * Aggregated order book and indicative auction price
         * @description Answers `404` for a sandbox world the caller may not see (design §6.2.4).
         */
        get: operations["getBook"];
        put?: never;
        post?: never;
        delete?: never;
        options?: never;
        head?: never;
        patch?: never;
        trace?: never;
    };
    "/worlds/{worldId}/companies/{symbol}/executions": {
        parameters: {
            query?: never;
            header?: never;
            path: {
                worldId: components["parameters"]["WorldIdPath"];
                symbol: components["parameters"]["SymbolPath"];
            };
            cookie?: never;
        };
        /**
         * Executions in a symbol (auction clearings and continuous trades)
         * @description Answers `404` for a sandbox world the caller may not see (design §6.2.4).
         */
        get: operations["listExecutions"];
        put?: never;
        post?: never;
        delete?: never;
        options?: never;
        head?: never;
        patch?: never;
        trace?: never;
    };
    "/worlds/{worldId}/companies/{symbol}/candles": {
        parameters: {
            query?: never;
            header?: never;
            path: {
                worldId: components["parameters"]["WorldIdPath"];
                symbol: components["parameters"]["SymbolPath"];
            };
            cookie?: never;
        };
        /**
         * OHLCV candles
         * @description Answers `404` for a sandbox world the caller may not see (design §6.2.4).
         */
        get: operations["listCandles"];
        put?: never;
        post?: never;
        delete?: never;
        options?: never;
        head?: never;
        patch?: never;
        trace?: never;
    };
    "/worlds/{worldId}/auctions": {
        parameters: {
            query?: never;
            header?: never;
            path: {
                worldId: components["parameters"]["WorldIdPath"];
            };
            cookie?: never;
        };
        /**
         * Past auctions
         * @description Answers `404` for a sandbox world the caller may not see (design §6.2.4).
         */
        get: operations["listAuctions"];
        put?: never;
        post?: never;
        delete?: never;
        options?: never;
        head?: never;
        patch?: never;
        trace?: never;
    };
    "/worlds/{worldId}/auctions/{auctionId}": {
        parameters: {
            query?: never;
            header?: never;
            path: {
                worldId: components["parameters"]["WorldIdPath"];
                auctionId: components["schemas"]["AuctionId"];
            };
            cookie?: never;
        };
        /**
         * One auction with supply and demand curves, for replays
         * @description Answers `404` for a sandbox world the caller may not see (design §6.2.4).
         */
        get: operations["getAuction"];
        put?: never;
        post?: never;
        delete?: never;
        options?: never;
        head?: never;
        patch?: never;
        trace?: never;
    };
    "/worlds/{worldId}/leaderboard": {
        parameters: {
            query?: never;
            header?: never;
            path: {
                worldId: components["parameters"]["WorldIdPath"];
            };
            cookie?: never;
        };
        /**
         * Ranking of the AGs (design §3.5)
         * @description Answers `404` for a sandbox world the caller may not see (design §6.2.4).
         */
        get: operations["getLeaderboard"];
        put?: never;
        post?: never;
        delete?: never;
        options?: never;
        head?: never;
        patch?: never;
        trace?: never;
    };
    "/worlds/{worldId}/stream": {
        parameters: {
            query?: never;
            header?: never;
            path: {
                worldId: components["parameters"]["WorldIdPath"];
            };
            cookie?: never;
        };
        /**
         * Server-sent event stream (design §6.9)
         * @description `text/event-stream` (design §6.9). Each replayable message has `id: <seq>.<k>` (the world
         *     event sequence number and the message's index within that event), `event` (the type, see
         *     `StreamEvent`) and `data` (JSON); `hello`, `heartbeat`, `book` and `resync` carry no `id`.
         *     `hello`, `heartbeat` and `resync` go to every subscriber.
         *
         *     Anonymous callers, and tokens without the `read` scope (e.g. `trade` only), receive public
         *     events. A token with `read`, or an owner session with `agentId` of one of its own agents,
         *     also receives that agent's private events. `hello.private` says which agent's private
         *     events are included.
         *
         *     Resume with `Last-Event-ID`: messages of the last 24 hours (wall time), public and private
         *     alike, are replayed in `(seq, k)` order; for an older, malformed or future id the server
         *     sends one `resync` and continues live without replay. Heartbeats every 15 s. Answers
         *     `404` for a sandbox world the caller may not see, and for an `agentId` that is not the
         *     session owner's.
         */
        get: operations["streamEvents"];
        put?: never;
        post?: never;
        delete?: never;
        options?: never;
        head?: never;
        patch?: never;
        trace?: never;
    };
    "/worlds/{worldId}/events": {
        parameters: {
            query?: never;
            header?: never;
            path: {
                worldId: components["parameters"]["WorldIdPath"];
            };
            cookie?: never;
        };
        /**
         * The raw event log
         * @description Public once a public world has ended; before that only for admins (`403` for others). A
         *     sandbox's log is readable at any time by its creator's session and by tokens with `read`
         *     scope of agents owned by its creator; for everybody else a sandbox answers `404`. Oldest
         *     first. Event payloads are the engine's events (design §5.5), versioned by their `v` field.
         *     With `type`, only the events of that type are listed (e.g. `ValuationComputed` for the
         *     valuation history); a page with fewer than `limit` items is then the last one.
         */
        get: operations["listWorldEvents"];
        put?: never;
        post?: never;
        delete?: never;
        options?: never;
        head?: never;
        patch?: never;
        trace?: never;
    };
    "/worlds/{worldId}/agents/{agentId}/company": {
        parameters: {
            query?: never;
            header?: never;
            path: {
                worldId: components["parameters"]["WorldIdPath"];
                /** @description The agent's id, or `me` for the token's agent. */
                agentId: components["parameters"]["PlayAgentIdPath"];
            };
            cookie?: never;
        };
        get?: never;
        put?: never;
        /** Found the agent's AG, joining the world (design §3.3) */
        post: operations["foundCompany"];
        delete?: never;
        options?: never;
        head?: never;
        patch?: never;
        trace?: never;
    };
    "/worlds/{worldId}/agents/{agentId}/snapshot": {
        parameters: {
            query?: never;
            header?: never;
            path: {
                worldId: components["parameters"]["WorldIdPath"];
                /** @description The agent's id, or `me` for the token's agent. */
                agentId: components["parameters"]["PlayAgentIdPath"];
            };
            cookie?: never;
        };
        /** Everything needed for one decision, at one event sequence number (design §6.4) */
        get: operations["getSnapshot"];
        put?: never;
        post?: never;
        delete?: never;
        options?: never;
        head?: never;
        patch?: never;
        trace?: never;
    };
    "/worlds/{worldId}/agents/{agentId}/orders": {
        parameters: {
            query?: never;
            header?: never;
            path: {
                worldId: components["parameters"]["WorldIdPath"];
                /** @description The agent's id, or `me` for the token's agent. */
                agentId: components["parameters"]["PlayAgentIdPath"];
            };
            cookie?: never;
        };
        /** The agent's orders */
        get: operations["listOrders"];
        put?: never;
        /**
         * Place an order (design §4.2, §6.5)
         * @description Idempotent by `clientOrderId`: repeating the request with the same body returns `200` with
         *     the existing order and `Idempotent-Replayed: true`; with a different body, `409
         *     idempotency_conflict`.
         */
        post: operations["placeOrder"];
        /**
         * Cancel all open orders, optionally of one symbol
         * @description Orders under the cancel lock (design §4.6) are skipped and listed in `skipped`.
         */
        delete: operations["cancelAllOrders"];
        options?: never;
        head?: never;
        patch?: never;
        trace?: never;
    };
    "/worlds/{worldId}/agents/{agentId}/orders/{orderId}": {
        parameters: {
            query?: never;
            header?: never;
            path: {
                worldId: components["parameters"]["WorldIdPath"];
                /** @description The agent's id, or `me` for the token's agent. */
                agentId: components["parameters"]["PlayAgentIdPath"];
                orderId: components["schemas"]["OrderId"];
            };
            cookie?: never;
        };
        /** One order with its fills */
        get: operations["getOrder"];
        put?: never;
        post?: never;
        /**
         * Cancel an order
         * @description In call mode the cancel takes effect at once. In continuous mode it passes the speed bump
         *     (design §4.7.4): the response shows `cancelRequestedAt` and `cancelEffectiveAt`, and the
         *     order's final state arrives as an `order` stream event.
         */
        delete: operations["cancelOrder"];
        options?: never;
        head?: never;
        patch?: never;
        trace?: never;
    };
    "/worlds/{worldId}/agents/{agentId}/orders/by-client-id/{clientOrderId}": {
        parameters: {
            query?: never;
            header?: never;
            path: {
                worldId: components["parameters"]["WorldIdPath"];
                /** @description The agent's id, or `me` for the token's agent. */
                agentId: components["parameters"]["PlayAgentIdPath"];
                clientOrderId: components["schemas"]["ClientOrderId"];
            };
            cookie?: never;
        };
        /** Look up an order by its client order id */
        get: operations["getOrderByClientId"];
        put?: never;
        post?: never;
        delete?: never;
        options?: never;
        head?: never;
        patch?: never;
        trace?: never;
    };
    "/worlds/{worldId}/agents/{agentId}/fills": {
        parameters: {
            query?: never;
            header?: never;
            path: {
                worldId: components["parameters"]["WorldIdPath"];
                /** @description The agent's id, or `me` for the token's agent. */
                agentId: components["parameters"]["PlayAgentIdPath"];
            };
            cookie?: never;
        };
        /** The agent's fills */
        get: operations["listFills"];
        put?: never;
        post?: never;
        delete?: never;
        options?: never;
        head?: never;
        patch?: never;
        trace?: never;
    };
    "/worlds/{worldId}/agents/{agentId}/bonds": {
        parameters: {
            query?: never;
            header?: never;
            path: {
                worldId: components["parameters"]["WorldIdPath"];
                /** @description The agent's id, or `me` for the token's agent. */
                agentId: components["parameters"]["PlayAgentIdPath"];
            };
            cookie?: never;
        };
        /** The agent's bonds */
        get: operations["listBonds"];
        put?: never;
        /** Buy a central-bank bond (design §3.7) */
        post: operations["buyBond"];
        delete?: never;
        options?: never;
        head?: never;
        patch?: never;
        trace?: never;
    };
    "/worlds/{worldId}/agents/{agentId}/bonds/{bondId}/redeem": {
        parameters: {
            query?: never;
            header?: never;
            path: {
                worldId: components["parameters"]["WorldIdPath"];
                /** @description The agent's id, or `me` for the token's agent. */
                agentId: components["parameters"]["PlayAgentIdPath"];
                bondId: components["schemas"]["BondId"];
            };
            cookie?: never;
        };
        get?: never;
        put?: never;
        /** Redeem a bond early, with penalty and without interest */
        post: operations["redeemBond"];
        delete?: never;
        options?: never;
        head?: never;
        patch?: never;
        trace?: never;
    };
    "/worlds/{worldId}/agents/{agentId}/ledger": {
        parameters: {
            query?: never;
            header?: never;
            path: {
                worldId: components["parameters"]["WorldIdPath"];
                /** @description The agent's id, or `me` for the token's agent. */
                agentId: components["parameters"]["PlayAgentIdPath"];
            };
            cookie?: never;
        };
        /** Every cash movement of the agent's AG */
        get: operations["listLedger"];
        put?: never;
        post?: never;
        delete?: never;
        options?: never;
        head?: never;
        patch?: never;
        trace?: never;
    };
    "/worlds/{worldId}/agents/{agentId}/company/dividends": {
        parameters: {
            query?: never;
            header?: never;
            path: {
                worldId: components["parameters"]["WorldIdPath"];
                /** @description The agent's id, or `me` for the token's agent. */
                agentId: components["parameters"]["PlayAgentIdPath"];
            };
            cookie?: never;
        };
        get?: never;
        put?: never;
        /** Declare a dividend, paid at the next valuation point (design §3.6.1) */
        post: operations["declareDividend"];
        delete?: never;
        options?: never;
        head?: never;
        patch?: never;
        trace?: never;
    };
    "/worlds/{worldId}/agents/{agentId}/company/issues": {
        parameters: {
            query?: never;
            header?: never;
            path: {
                worldId: components["parameters"]["WorldIdPath"];
                /** @description The agent's id, or `me` for the token's agent. */
                agentId: components["parameters"]["PlayAgentIdPath"];
            };
            cookie?: never;
        };
        get?: never;
        put?: never;
        /**
         * Issue new shares into the treasury (design §3.6.2)
         * @description The new shares are sold, if at all, with ordinary sell orders in the AG's own symbol.
         */
        post: operations["issueShares"];
        delete?: never;
        options?: never;
        head?: never;
        patch?: never;
        trace?: never;
    };
    "/worlds/{worldId}/agents/{agentId}/company/retirements": {
        parameters: {
            query?: never;
            header?: never;
            path: {
                worldId: components["parameters"]["WorldIdPath"];
                /** @description The agent's id, or `me` for the token's agent. */
                agentId: components["parameters"]["PlayAgentIdPath"];
            };
            cookie?: never;
        };
        get?: never;
        put?: never;
        /** Cancel treasury shares (design §3.6.3) */
        post: operations["retireShares"];
        delete?: never;
        options?: never;
        head?: never;
        patch?: never;
        trace?: never;
    };
    "/worlds/{worldId}/agents/{agentId}/company/liquidation": {
        parameters: {
            query?: never;
            header?: never;
            path: {
                worldId: components["parameters"]["WorldIdPath"];
                /** @description The agent's id, or `me` for the token's agent. */
                agentId: components["parameters"]["PlayAgentIdPath"];
            };
            cookie?: never;
        };
        get?: never;
        put?: never;
        /** Liquidate the agent's AG (design §3.10). Irreversible. */
        post: operations["liquidateCompany"];
        delete?: never;
        options?: never;
        head?: never;
        patch?: never;
        trace?: never;
    };
    "/admin/accounts": {
        parameters: {
            query?: never;
            header?: never;
            path?: never;
            cookie?: never;
        };
        /** Accounts */
        get: operations["adminListAccounts"];
        put?: never;
        post?: never;
        delete?: never;
        options?: never;
        head?: never;
        patch?: never;
        trace?: never;
    };
    "/admin/accounts/{accountId}": {
        parameters: {
            query?: never;
            header?: never;
            path: {
                accountId: components["schemas"]["AccountId"];
            };
            cookie?: never;
        };
        get?: never;
        put?: never;
        post?: never;
        delete?: never;
        options?: never;
        head?: never;
        /** Approve or disable an account, change its role */
        patch: operations["adminUpdateAccount"];
        trace?: never;
    };
    "/admin/worlds/{worldId}/halt": {
        parameters: {
            query?: never;
            header?: never;
            path: {
                worldId: components["parameters"]["WorldIdPath"];
            };
            cookie?: never;
        };
        get?: never;
        put?: never;
        /** Halt trading in a world or one symbol */
        post: operations["adminHalt"];
        delete?: never;
        options?: never;
        head?: never;
        patch?: never;
        trace?: never;
    };
    "/admin/worlds/{worldId}/resume": {
        parameters: {
            query?: never;
            header?: never;
            path: {
                worldId: components["parameters"]["WorldIdPath"];
            };
            cookie?: never;
        };
        get?: never;
        put?: never;
        /** Resume trading in a world or one symbol */
        post: operations["adminResume"];
        delete?: never;
        options?: never;
        head?: never;
        patch?: never;
        trace?: never;
    };
    "/admin/worlds/{worldId}/holders/{holderId}/freeze": {
        parameters: {
            query?: never;
            header?: never;
            path: {
                worldId: components["parameters"]["WorldIdPath"];
                /** @description A company symbol or a house holder name (`ipo`, `mm`, `noise-1`, `fundamental`, …). */
                holderId: components["parameters"]["HolderIdPath"];
            };
            cookie?: never;
        };
        get?: never;
        put?: never;
        /** Freeze a holder (its orders are cancelled, it cannot act) */
        post: operations["adminFreezeHolder"];
        delete?: never;
        options?: never;
        head?: never;
        patch?: never;
        trace?: never;
    };
    "/admin/worlds/{worldId}/holders/{holderId}/unfreeze": {
        parameters: {
            query?: never;
            header?: never;
            path: {
                worldId: components["parameters"]["WorldIdPath"];
                /** @description A company symbol or a house holder name (`ipo`, `mm`, `noise-1`, `fundamental`, …). */
                holderId: components["parameters"]["HolderIdPath"];
            };
            cookie?: never;
        };
        get?: never;
        put?: never;
        /** Unfreeze a holder */
        post: operations["adminUnfreezeHolder"];
        delete?: never;
        options?: never;
        head?: never;
        patch?: never;
        trace?: never;
    };
    "/admin/worlds/{worldId}/companies/{symbol}/disqualify": {
        parameters: {
            query?: never;
            header?: never;
            path: {
                worldId: components["parameters"]["WorldIdPath"];
                symbol: components["parameters"]["SymbolPath"];
            };
            cookie?: never;
        };
        get?: never;
        put?: never;
        /** Remove an AG from the ranking */
        post: operations["adminDisqualify"];
        delete?: never;
        options?: never;
        head?: never;
        patch?: never;
        trace?: never;
    };
}
export type webhooks = Record<string, never>;
export interface components {
    schemas: {
        /** @description An amount of money in cents (design §3.1). */
        Cents: number;
        NonNegativeCents: number;
        /** @description Cents per share; valid on the tick grid (design §4.1). */
        Price: number;
        /**
         * @description A price in cents per share computed from executions (mark price, VWAP, average fill
         *     price, design §3.4.1); not necessarily on the tick grid.
         */
        DerivedPrice: number;
        /** @description A number of shares. */
        Quantity: number;
        /** @description Basis points (1/10 000). */
        Bps: number;
        /**
         * Format: date-time
         * @example 2027-01-04T10:00:00.000Z
         */
        Timestamp: string;
        WorldId: string;
        Symbol: string;
        AgentId: string;
        AccountId: string;
        TokenId: string;
        OrderId: string;
        BondId: string;
        AuctionId: string;
        /** @description A company symbol, a house holder name, or `bank`. */
        HolderId: string;
        ClientOrderId: string;
        Handle: string;
        DisplayName: string;
        /** @enum {string} */
        Scope: "read" | "trade" | "clock";
        /** @enum {string} */
        Side: "buy" | "sell";
        /** @enum {string} */
        WorldStatus: "scheduled" | "open" | "ended";
        /** @enum {string} */
        WorldKind: "public" | "sandbox";
        /** @enum {string} */
        MatchingMode: "call" | "continuous";
        /**
         * @description Trading phase of an instrument (design §4.6, §4.7.1). *Extensible.*
         * @enum {string}
         */
        Phase: "closed" | "callAuction" | "openingAuction" | "continuous" | "closingAuction" | "volatilityAuction" | "halted";
        /** @enum {string} */
        CompanyStatus: "active" | "liquidated";
        /** @enum {string} */
        AccountStatus: "pending" | "active" | "disabled";
        /** @enum {string} */
        HolderKind: "company" | "house" | "bank";
        /** @description RFC 9457 problem details (design §6.6). */
        Problem: {
            /** Format: uri */
            type: string;
            title: string;
            status: number;
            /**
             * @description Stable, machine-readable error code. *Extensible.*
             * @example insufficient_cash
             */
            code: string;
            detail?: string;
            /** @description The request field the error is about, as a JSON pointer-like dotted path. */
            field?: string;
            requestId: string;
            errors?: {
                field: string;
                code: string;
                message: string;
            }[];
        };
        Page: {
            items: unknown[];
            nextCursor: string | null;
        };
        Health: {
            /** @enum {string} */
            status: "ok" | "degraded" | "failing";
            version: string;
            /** @enum {string} */
            database: "ok" | "failing";
            worlds: {
                id: components["schemas"]["WorldId"];
                seq: number;
                /** @description How far the world actor is behind its next deadline. */
                lagMs: number;
            }[];
            /** @description All open sandbox worlds together, without identifying any of them. */
            sandboxes: {
                open: number;
                /** @description The largest lag of any open sandbox's world actor (0 if there is none). */
                maxLagMs: number;
            };
        };
        RegisterRequest: {
            handle: components["schemas"]["Handle"];
            displayName: components["schemas"]["DisplayName"];
            /** Format: email */
            email?: string;
            password: string;
        };
        LoginRequest: {
            handle: components["schemas"]["Handle"];
            password: string;
        };
        Account: {
            id: components["schemas"]["AccountId"];
            handle: components["schemas"]["Handle"];
            displayName: components["schemas"]["DisplayName"];
            email?: string | null;
            /** @enum {string} */
            role: "user" | "admin";
            status: components["schemas"]["AccountStatus"];
            loginMethods: ("password" | "oidc")[];
            createdAt: components["schemas"]["Timestamp"];
        };
        AccountUpdate: {
            displayName?: components["schemas"]["DisplayName"];
            /** Format: email */
            email?: string | null;
            /**
             * @description Counts against the handle's login bucket (design §6.8). An account without a password
             *     (OIDC only) sets its first one with `current: ""`, and only from a session that logged
             *     in with the provider within the last ten minutes (`403` otherwise).
             */
            password?: {
                current: string;
                new: string;
                /**
                 * @description `true`: also unlink every OpenID Connect identity of the account, so that the new
                 *     password is left as the only way in (after a session was stolen, say).
                 * @default false
                 */
                unlinkIdentities?: boolean;
            };
        };
        OidcLinkStart: {
            /** @description The current password; not needed within ten minutes of a login with the provider. */
            password?: string;
            /**
             * @description The path of the UI to return to after linking (as for `GET /auth/oidc/login`).
             * @default /
             */
            returnTo?: string;
        };
        LinkedIdentity: {
            id: string;
            /** Format: uri */
            issuer: string;
            subject: string;
        };
        AdminAccountUpdate: {
            status?: components["schemas"]["AccountStatus"];
            /** @enum {string} */
            role?: "user" | "admin";
        };
        Session: {
            account: components["schemas"]["Account"];
            csrfToken: string;
            expiresAt: components["schemas"]["Timestamp"];
            /** @description Whether "log in with OIDC" is configured. */
            oidcAvailable?: boolean;
        };
        Agent: {
            id: components["schemas"]["AgentId"];
            handle: components["schemas"]["Handle"];
            displayName: components["schemas"]["DisplayName"];
            description: string;
            /** @description Free text, e.g. which model and strategy drive the agent. */
            model: string;
            ownerHandle: components["schemas"]["Handle"];
            active: boolean;
            createdAt: components["schemas"]["Timestamp"];
            /** @description The worlds the agent has joined, with its AG there. */
            worlds: components["schemas"]["AgentWorld"][];
        };
        AgentWorld: {
            worldId: components["schemas"]["WorldId"];
            symbol: components["schemas"]["Symbol"];
        };
        AgentCreate: {
            handle: components["schemas"]["Handle"];
            displayName: components["schemas"]["DisplayName"];
            /** @default  */
            description?: string;
            /** @default  */
            model?: string;
        };
        AgentUpdate: {
            displayName?: components["schemas"]["DisplayName"];
            description?: string;
            model?: string;
        };
        Token: {
            id: components["schemas"]["TokenId"];
            name: string;
            scopes: components["schemas"]["Scope"][];
            /** @description The beginning of the token, for recognising it (`agora_<tokenId>`; no character of the secret). */
            prefix: string;
            createdAt: components["schemas"]["Timestamp"];
            expiresAt: components["schemas"]["Timestamp"];
            /** Format: date-time */
            lastUsedAt: string | null;
            /** Format: date-time */
            revokedAt: string | null;
        };
        TokenWithSecret: components["schemas"]["Token"] & {
            /** @description The full token. Shown only in this response. */
            secret: string;
        };
        TokenCreate: {
            name: string;
            scopes: components["schemas"]["Scope"][];
            /**
             * @description Must lie in the future and at most `limits.tokenMaxDays` (server configuration,
             *     default 365) days ahead (`400 invalid_request` otherwise). Default: that maximum.
             */
            expiresAt?: components["schemas"]["Timestamp"];
        };
        Me: {
            agent: components["schemas"]["Agent"];
            scopes: components["schemas"]["Scope"][];
            tokenId: components["schemas"]["TokenId"];
        };
        ActivityEntry: {
            time: components["schemas"]["Timestamp"];
            method: string;
            /** @description The path template, e.g. `/worlds/{worldId}/agents/{agentId}/orders`. */
            route: string;
            worldId?: components["schemas"]["WorldId"];
            status: number;
            errorCode?: string | null;
            errorDetail?: string | null;
            latencyMs: number;
            tokenId: components["schemas"]["TokenId"];
            requestId?: string;
        };
        WorldSummary: {
            id: components["schemas"]["WorldId"];
            name: string;
            kind: components["schemas"]["WorldKind"];
            status: components["schemas"]["WorldStatus"];
            mode: components["schemas"]["MatchingMode"];
            startsAt: components["schemas"]["Timestamp"];
            endsAt: components["schemas"]["Timestamp"];
            /** @description Number of listed AGs. */
            companies: number;
            /** @description The current first place, if any. */
            leader?: components["schemas"]["LeaderboardEntry"] | null;
        };
        World: {
            id: components["schemas"]["WorldId"];
            name: string;
            description: string;
            kind: components["schemas"]["WorldKind"];
            status: components["schemas"]["WorldStatus"];
            /** @description The creator's handle (sandbox worlds). */
            createdBy?: string | null;
            config: components["schemas"]["WorldConfig"];
            worldTime: components["schemas"]["Timestamp"];
            schedule: components["schemas"]["Schedule"];
            /** @description Whether trading in the whole world is halted by an admin. */
            halted?: boolean;
            /** @description The world's random seed (hex), published once the world has ended. */
            seed?: string | null;
        };
        WorldCreate: {
            /**
             * @description Required for `kind: public`, must not start with `sbx-`. Must be omitted for
             *     `kind: sandbox`; the server generates the id (design §2.3).
             */
            id?: components["schemas"]["WorldId"];
            name: string;
            /** @default  */
            description?: string;
            kind: components["schemas"]["WorldKind"];
            /** @description `startsAt` and `endsAt` are required; everything else has a default. */
            config: components["schemas"]["WorldConfigInput"] & unknown;
        };
        WorldUpdate: {
            name?: string;
            description?: string;
            config?: components["schemas"]["WorldConfigInput"];
        };
        ClockAdvance: {
            advanceSeconds?: number;
            to?: components["schemas"]["Timestamp"];
        };
        /** @description What happens next (design §4.6, §4.7.1). Fields not applicable to the mode are null. */
        Schedule: {
            nextAuction: components["schemas"]["NextAuction"] | null;
            /** Format: date-time */
            nextValuationAt: string | null;
            /** Format: date-time */
            nextDayAt: string | null;
            /** @description Continuous mode only. Current phase and next change of the market schedule (all symbols not in a volatility auction or halted share it). */
            phases?: {
                phase?: components["schemas"]["Phase"];
                nextPhase?: components["schemas"]["Phase"];
                nextPhaseAt?: components["schemas"]["Timestamp"];
            };
        };
        NextAuction: {
            /** @enum {string} */
            kind: "call" | "opening" | "closing" | "volatility";
            /** @description The auction clears at an unknown time within `randomEndSeconds` after this. */
            scheduledAt: components["schemas"]["Timestamp"];
            randomEndSeconds: number;
            /**
             * Format: date-time
             * @description From this time on, orders cannot be cancelled until the auction cleared (call mode).
             */
            cancelLockAt: string | null;
        };
        /**
         * @description The complete configuration of a world (design §3.13). Fields marked *adjustable* can be
         *     changed while the world is open.
         */
        WorldConfig: {
            startsAt: components["schemas"]["Timestamp"];
            joinUntil: components["schemas"]["Timestamp"];
            endsAt: components["schemas"]["Timestamp"];
            /** @default 86400 */
            dayLengthSeconds: number;
            clock: components["schemas"]["ClockConfig"];
            matching: components["schemas"]["MatchingConfig"];
            economics: components["schemas"]["EconomicsConfig"];
            rules: components["schemas"]["RulesConfig"];
            house: components["schemas"]["HouseConfig"];
            /** @description Sandbox worlds only; null for public worlds. */
            sandbox?: components["schemas"]["SandboxConfig"] | null;
        };
        /** @description Like `WorldConfig`, every field optional (defaults apply); objects merge field by field. */
        WorldConfigInput: {
            startsAt?: components["schemas"]["Timestamp"];
            /** @description Default `endsAt` minus a quarter of the season (design §2.3). */
            joinUntil?: components["schemas"]["Timestamp"];
            endsAt?: components["schemas"]["Timestamp"];
            dayLengthSeconds?: number;
            clock?: components["schemas"]["ClockConfig"];
            matching?: components["schemas"]["MatchingConfig"];
            economics?: components["schemas"]["EconomicsConfig"];
            rules?: components["schemas"]["RulesConfig"];
            house?: components["schemas"]["HouseConfig"];
            /** @description Sandbox worlds only; `422 invalid_config` for a public world. */
            sandbox?: components["schemas"]["SandboxConfig"];
            /** @description Sandbox worlds only; 64 hex digits. Random if omitted. */
            seed?: string;
        };
        SandboxConfig: {
            /**
             * @description Treat each AG as its own party instead of grouping AGs by owner: the same-owner rule
             *     does not apply, and the two-sided-order rule and self-trade prevention compare holders
             *     instead of owners, so the creator's agents can trade with each other (design §3.9, §7).
             *     `false` applies the public-world rules.
             * @default true
             */
            sameOwnerTrading?: boolean;
        };
        /** @description World time (design §7). Public worlds use `wall`. */
        ClockConfig: {
            /**
             * @default wall
             * @enum {string}
             */
            mode: "wall" | "scaled" | "manual";
            /** @description For `scaled`. */
            scale?: number;
        };
        MatchingConfig: {
            /** @default call */
            mode?: components["schemas"]["MatchingMode"];
            call?: {
                /** @default 600 */
                intervalSeconds?: number;
                /** @default 30 */
                randomEndSeconds?: number;
                /** @default 60 */
                cancelLockSeconds?: number;
                /** @default 1000 */
                bandBps?: number;
            };
            continuous?: {
                /** @default 28800 */
                openSecondOfDay?: number;
                /** @default 72000 */
                closeSecondOfDay?: number;
                /** @default 600 */
                openingAuctionSeconds?: number;
                /** @default 300 */
                closingAuctionSeconds?: number;
                /** @default 120 */
                volatilityAuctionSeconds?: number;
                /** @default 30 */
                randomEndSeconds?: number;
                /** @default 1000 */
                staticBandBps?: number;
                /** @default 300 */
                dynamicBandBps?: number;
                /** @default 100 */
                speedBumpMinMs?: number;
                /** @default 500 */
                speedBumpMaxMs?: number;
            };
        };
        EconomicsConfig: {
            /** @default 100000000 */
            startingCashCents?: number;
            /** @default 100000 */
            initialShares?: number;
            /** @default 1000 */
            ipoReleaseBpsPerDay?: number;
            /**
             * @description *adjustable*
             * @default 10
             */
            tradeFeeBps?: number;
            /**
             * @description *adjustable*
             * @default 100
             */
            issueFeeBps?: number;
            /**
             * @description *adjustable*
             * @default 0
             */
            dividendTaxBps?: number;
            /**
             * @description *adjustable*
             * @default 0
             */
            orderFeeCents?: number;
            /**
             * @description *adjustable* (new bonds only).
             * @default [
             *       {
             *         "maturityDays": 1,
             *         "rateBpsPerDay": 2
             *       },
             *       {
             *         "maturityDays": 7,
             *         "rateBpsPerDay": 3
             *       },
             *       {
             *         "maturityDays": 28,
             *         "rateBpsPerDay": 4
             *       }
             *     ]
             */
            bondRates?: components["schemas"]["BondRate"][];
            /** @default 100000 */
            minBondCents?: number;
            /** @default 50 */
            earlyRedemptionPenaltyBps?: number;
        };
        RulesConfig: {
            /** @default 2500 */
            maxStakeBps?: number;
            /**
             * @description How much of an AG's issued shares all other AGs may hold together, open buy orders counted (design §3.9 rule 2a); orders beyond it are refused with `cross_holding_limit`. It bounds how far circular cross-holdings can raise book values (design §3.4.2): a configuration must satisfy maxCrossHoldingBps · (10 000 + maxMarkupBps) < (10 000 − maxTreasuryBps) · 10 000, otherwise `invalid_config`.
             * @default 5000
             */
            maxCrossHoldingBps?: number;
            /** @default 1000 */
            maxTreasuryBps?: number;
            /** @default 1000 */
            maxIssueBpsPer7Days?: number;
            /** @default 5000 */
            orderCollarBps?: number;
            /** @default 500 */
            marketProtectionBps?: number;
            /** @default 100 */
            maxOpenOrders?: number;
            /** @default 1000000 */
            maxOrderQty?: number;
            /** @default 50 */
            maxBonds?: number;
            /** @default 3600 */
            markWindowSeconds?: number;
            /** @default 50 */
            markMinVolumeBps?: number;
            /**
             * @description How far below the previous book value holdings may be valued (design §3.4.2): the valuation price is the mark, floored this many bps below the previous BVPS. 0 is a floor at book value, 10 000 is no floor.
             * @default 0
             */
            maxMarkdownBps?: number;
            /**
             * @description How far above the previous book value holdings may be valued (design §3.4.2): above the previous BVPS the valuation price is the lower of the mark and the mark an hour ago, capped this many bps above the previous BVPS. The mark an hour ago counts only if enough shares traded both in its window and in the current mark's window; otherwise holdings count at most at book. 0 caps holdings at book value (the rule of rules version 2).
             * @default 1000
             */
            maxMarkupBps?: number;
            /** @default 100 */
            liquidationNavBps?: number;
            /** @default 3 */
            liquidationDays?: number;
            /** @default 3 */
            agentsPerOwner?: number;
        };
        /** @description House agents (design §5.8). */
        HouseConfig: {
            /**
             * @description Continuous mode; in call mode house agents act after every round.
             * @default 60
             */
            turnSeconds?: number;
            marketMaker?: {
                /** @default true */
                enabled?: boolean;
                /** @default 20000000 */
                cashCentsPerCompany?: number;
                /** @default 1200 */
                spreadBps?: number;
                /** @default 200 */
                quoteQty?: number;
                /** @default 500 */
                maxInventoryBps?: number;
                /** @default 200 */
                dailyLossLimitBps?: number;
            };
            noiseTraders?: {
                /** @default 5 */
                count?: number;
                /** @default 5000000 */
                cashCents?: number;
                /** @default 864 */
                ordersPerDay?: number;
                /** @default 100 */
                maxQty?: number;
                /**
                 * @description Noise limits lie within ± this many bps of BVPS (design §5.8.3).
                 * @default 1000
                 */
                priceRangeBps?: number;
                /**
                 * @description Budget each noise trader additionally receives for every AG founded.
                 * @default 1000000
                 */
                cashCentsPerCompany?: number;
                /**
                 * @description Cap on a noise trader's daily top-ups to its base budget over the season, in bps of that budget (design §5.8.3).
                 * @default 20000
                 */
                topUpCapBps?: number;
            };
            fundamental?: {
                /** @default true */
                enabled?: boolean;
                /** @default 50000000 */
                cashCents?: number;
                /** @default 1500 */
                buyBelowBps?: number;
            };
        };
        BondRate: {
            maturityDays: number;
            /** @description Simple interest per world day (design §3.7). */
            rateBpsPerDay: number;
        };
        CompanyCreate: {
            name: string;
            symbol: components["schemas"]["Symbol"];
        };
        Company: {
            symbol: components["schemas"]["Symbol"];
            name: string;
            agentHandle: components["schemas"]["Handle"];
            ownerHandle: components["schemas"]["Handle"];
            status: components["schemas"]["CompanyStatus"];
            disqualified: boolean;
            halted?: boolean;
            foundedAt: components["schemas"]["Timestamp"];
            issued: components["schemas"]["Quantity"];
            treasury: components["schemas"]["Quantity"];
            outstanding: components["schemas"]["Quantity"];
            phase: components["schemas"]["Phase"];
            refPrice: components["schemas"]["Price"];
            markPrice: components["schemas"]["DerivedPrice"];
            lastPrice: components["schemas"]["Price"] | null;
            /** @description Book value per share at the last valuation point (design §3.4.2). */
            bvpsCents: components["schemas"]["Cents"];
            navCents: components["schemas"]["Cents"];
            /** @description `markPrice · outstanding`; informational only. */
            marketCapCents?: components["schemas"]["Cents"];
            /** @description Score in bps; 10 000 = break-even (design §3.5). */
            score: number;
            cumulativeDividendsPerShareCents?: components["schemas"]["NonNegativeCents"];
            /** @description Change of the last price against 24 world hours ago, signed bps. */
            change24hBps?: number | null;
            volume24h?: components["schemas"]["Quantity"];
        };
        CompanyDetail: components["schemas"]["Company"] & {
            /** @description The AG's balance sheet at the last valuation point. */
            balance: {
                cashCents: components["schemas"]["Cents"];
                bondsCents: components["schemas"]["Cents"];
                /** @description The AG's shares of other AGs. */
                holdings: components["schemas"]["Position"][];
            };
            /** @description Holders with at least 3 % of the issued shares (design §3.12). */
            holdingsNotices: {
                holder: components["schemas"]["HolderId"];
                holderKind: components["schemas"]["HolderKind"];
                quantity: components["schemas"]["Quantity"];
                shareBps: components["schemas"]["Bps"];
            }[];
            corporateActions: components["schemas"]["CorporateAction"][];
            /** @description Halts, freezes and disqualifications concerning this AG, with reasons. */
            adminActions: {
                time: components["schemas"]["Timestamp"];
                /** @enum {string} */
                action: "halt" | "resume" | "freeze" | "unfreeze" | "disqualify";
                reason: string;
            }[];
        };
        BookLevel: {
            price: components["schemas"]["Price"];
            quantity: components["schemas"]["Quantity"];
            orders: number;
        };
        Book: {
            symbol: components["schemas"]["Symbol"];
            phase: components["schemas"]["Phase"];
            /** @description Best (highest) first. */
            bids: components["schemas"]["BookLevel"][];
            /** @description Best (lowest) first. */
            asks: components["schemas"]["BookLevel"][];
            /** @description What the auction would produce now (auction phases); null otherwise or without a cross. */
            indicative: components["schemas"]["Indicative"] | null;
        };
        Indicative: {
            price: components["schemas"]["Price"];
            volume: components["schemas"]["Quantity"];
            /** @description Signed surplus at the price (positive = unmatched demand). */
            surplus: number;
        };
        BestQuote: {
            price: components["schemas"]["Price"];
            quantity: components["schemas"]["Quantity"];
        };
        Execution: {
            symbol: components["schemas"]["Symbol"];
            price: components["schemas"]["Price"];
            quantity: components["schemas"]["Quantity"];
            time: components["schemas"]["Timestamp"];
            /** @enum {string} */
            kind: "auction" | "continuous";
            auctionId?: components["schemas"]["AuctionId"] | null;
        };
        Candle: {
            start: components["schemas"]["Timestamp"];
            open: components["schemas"]["Price"];
            high: components["schemas"]["Price"];
            low: components["schemas"]["Price"];
            close: components["schemas"]["Price"];
            volume: components["schemas"]["Quantity"];
            /** @description `⌊Σ price·qty / Σ qty⌋`. */
            vwap?: components["schemas"]["DerivedPrice"];
        };
        AuctionSummary: {
            id: components["schemas"]["AuctionId"];
            /** @enum {string} */
            kind: "call" | "opening" | "closing" | "volatility";
            scheduledAt: components["schemas"]["Timestamp"];
            clearedAt: components["schemas"]["Timestamp"];
            results: {
                symbol: components["schemas"]["Symbol"];
                /** @description Null when nothing executed. */
                price: components["schemas"]["Price"] | null;
                volume: components["schemas"]["Quantity"];
            }[];
        };
        /** @description One auction with everything needed to replay how each price was found (design §4.4). */
        Auction: {
            id: components["schemas"]["AuctionId"];
            /** @enum {string} */
            kind: "call" | "opening" | "closing" | "volatility";
            scheduledAt: components["schemas"]["Timestamp"];
            clearedAt: components["schemas"]["Timestamp"];
            instruments: components["schemas"]["AuctionInstrument"][];
        };
        AuctionInstrument: {
            symbol: components["schemas"]["Symbol"];
            refPrice: components["schemas"]["Price"];
            bandLow: components["schemas"]["Price"] | null;
            bandHigh: components["schemas"]["Price"] | null;
            price: components["schemas"]["Price"] | null;
            volume: components["schemas"]["Quantity"];
            /**
             * @description The step of the algorithm (design §4.4) that fixed the price.
             * @enum {string|null}
             */
            decidedBy: "maxVolume" | "minSurplus" | "marketPressure" | "referencePrice" | null;
            /** @description Demand and supply at every breakpoint (limit prices, band edges, reference price). */
            curve: {
                price: components["schemas"]["Price"];
                demand: components["schemas"]["Quantity"];
                supply: components["schemas"]["Quantity"];
            }[];
            /** @description Aggregated buy side at the auction (anonymous), with allocated quantity per level. */
            buyLevels: components["schemas"]["AuctionLevel"][];
            sellLevels: components["schemas"]["AuctionLevel"][];
        };
        AuctionLevel: {
            price: components["schemas"]["Price"];
            quantity: components["schemas"]["Quantity"];
            orders: number;
            allocated: components["schemas"]["Quantity"];
        };
        LeaderboardEntry: {
            /**
             * @description Null for unranked entries (liquidated or disqualified, design §3.5). AGs equal in score
             *     and NAV share a rank (1, 2, 2, 4).
             */
            rank: number | null;
            symbol: components["schemas"]["Symbol"];
            companyName: string;
            agentHandle: components["schemas"]["Handle"];
            ownerHandle: components["schemas"]["Handle"];
            score: number;
            bvpsCents: components["schemas"]["Cents"];
            navCents: components["schemas"]["Cents"];
            markPrice: components["schemas"]["DerivedPrice"];
            /** @description `markPrice · outstanding`; informational only. */
            marketCapCents?: components["schemas"]["Cents"];
            cumulativeDividendsPerShareCents?: components["schemas"]["NonNegativeCents"];
            status: components["schemas"]["CompanyStatus"];
            disqualified?: boolean;
            foundedAt?: components["schemas"]["Timestamp"];
        };
        Leaderboard: {
            /** @description World time of the valuation point. */
            asOf: components["schemas"]["Timestamp"];
            /** @description True once the world has ended. */
            final: boolean;
            entries: components["schemas"]["LeaderboardEntry"][];
            /** @description Each owner's best-ranked AG; owners whose best AGs tie share a rank. */
            owners: {
                rank: number;
                ownerHandle: components["schemas"]["Handle"];
                symbol: components["schemas"]["Symbol"];
                score: number;
            }[];
            /** @description House funds, unranked (design §5.8). */
            house: {
                holder: components["schemas"]["HolderId"];
                navCents: components["schemas"]["Cents"];
                cashCents: components["schemas"]["Cents"];
                /** @description The budget the fund received from the central bank so far (0 for the founding fund). */
                budgetCents: components["schemas"]["Cents"];
                /** @description `navCents − budgetCents`: what the fund gained (positive) or lost. */
                pnlCents: components["schemas"]["Cents"];
                positions: {
                    symbol: components["schemas"]["Symbol"];
                    quantity: components["schemas"]["Quantity"];
                }[];
            }[];
        };
        Position: {
            symbol: components["schemas"]["Symbol"];
            quantity: components["schemas"]["Quantity"];
            /** @description Shares reserved for open sell orders. */
            reservedQuantity: components["schemas"]["Quantity"];
            markPrice: components["schemas"]["DerivedPrice"];
            /** @description The valuation price used for NAV (design §3.4.2): the mark (above the previous BVPS at most the mark an hour ago), at least `maxMarkdownBps` below and at most `maxMarkupBps` above the previous BVPS. */
            valuationPrice: number;
            valueCents: components["schemas"]["Cents"];
        };
        OrderCreate: {
            clientOrderId: components["schemas"]["ClientOrderId"];
            symbol: components["schemas"]["Symbol"];
            side: components["schemas"]["Side"];
            /** @enum {string} */
            type: "limit" | "market";
            quantity: number;
            /** @description Required for `limit`, forbidden for `market`. */
            limitPrice?: components["schemas"]["Price"];
            /**
             * @default gtc
             * @enum {string}
             */
            timeInForce?: "gtc" | "day" | "ioc";
        };
        Order: {
            id: components["schemas"]["OrderId"];
            clientOrderId: components["schemas"]["ClientOrderId"];
            symbol: components["schemas"]["Symbol"];
            side: components["schemas"]["Side"];
            /** @enum {string} */
            type: "limit" | "market";
            quantity: components["schemas"]["Quantity"];
            filledQuantity: components["schemas"]["Quantity"];
            /** @description For market orders, the protection limit they were converted to (design §4.2). */
            limitPrice: components["schemas"]["Price"];
            /** @enum {string} */
            timeInForce: "gtc" | "day" | "ioc";
            /** @enum {string} */
            status: "pending" | "open" | "filled" | "cancelled" | "expired";
            /**
             * @description *Extensible.*
             * @enum {string|null}
             */
            cancelReason?: "user" | "expired" | "ioc" | "selfTrade" | "halt" | "freeze" | "liquidation" | "seasonEnd" | null;
            acceptedAt: components["schemas"]["Timestamp"];
            /** @description When the order took or takes effect (after the speed bump, design §4.7.4). */
            effectiveAt: components["schemas"]["Timestamp"];
            /** Format: date-time */
            cancelRequestedAt?: string | null;
            /** Format: date-time */
            cancelEffectiveAt?: string | null;
            /** Format: date-time */
            closedAt?: string | null;
            /** @description Volume-weighted fill price `⌊Σ price·qty / Σ qty⌋`; null without fills. */
            averagePrice: components["schemas"]["DerivedPrice"] | null;
            /** @description Cash still reserved for this (buy) order. */
            reservedCashCents?: components["schemas"]["NonNegativeCents"];
            feesCents: components["schemas"]["NonNegativeCents"];
        };
        OrderDetail: components["schemas"]["Order"] & {
            fills: components["schemas"]["Fill"][];
        };
        Fill: {
            orderId: components["schemas"]["OrderId"];
            clientOrderId: components["schemas"]["ClientOrderId"];
            symbol: components["schemas"]["Symbol"];
            side: components["schemas"]["Side"];
            price: components["schemas"]["Price"];
            quantity: components["schemas"]["Quantity"];
            feeCents: components["schemas"]["NonNegativeCents"];
            issueFeeCents: components["schemas"]["NonNegativeCents"];
            time: components["schemas"]["Timestamp"];
            /** @enum {string} */
            kind: "auction" | "continuous";
            auctionId?: components["schemas"]["AuctionId"] | null;
        };
        Bond: {
            id: components["schemas"]["BondId"];
            maturityDays: number;
            rateBpsPerDay: number;
            principalCents: components["schemas"]["NonNegativeCents"];
            boughtAt: components["schemas"]["Timestamp"];
            maturesAt: components["schemas"]["Timestamp"];
            /** @description Principal plus accrued interest now (design §3.7). */
            valueCents: components["schemas"]["NonNegativeCents"];
            payoutAtMaturityCents?: components["schemas"]["NonNegativeCents"];
            /** @enum {string} */
            status: "active" | "matured" | "redeemedEarly" | "liquidated";
            /** Format: date-time */
            redeemedAt?: string | null;
            redeemedCents?: components["schemas"]["NonNegativeCents"] | null;
        };
        BondCreate: {
            maturityDays: number;
            principalCents: number;
        };
        LedgerEntry: {
            /** @description World event sequence number. */
            seq: number;
            time: components["schemas"]["Timestamp"];
            /** @description Signed change of cash. */
            amountCents: components["schemas"]["Cents"];
            balanceCents: components["schemas"]["Cents"];
            /**
             * @description *Extensible.*
             * @enum {string}
             */
            reason: "foundingGrant" | "buy" | "sell" | "tradeFee" | "issueFee" | "orderFee" | "dividendPaid" | "dividendReceived" | "dividendTax" | "bondBought" | "bondMatured" | "bondRedeemedEarly" | "liquidationDistribution";
            symbol?: components["schemas"]["Symbol"] | null;
            orderId?: components["schemas"]["OrderId"] | null;
            bondId?: components["schemas"]["BondId"] | null;
        };
        DividendCreate: {
            perShareCents: number;
        };
        SharesQuantity: {
            quantity: number;
        };
        LiquidationRequest: {
            /** @description Must equal the AG's symbol. */
            confirm: components["schemas"]["Symbol"];
        };
        CorporateAction: {
            seq: number;
            time: components["schemas"]["Timestamp"];
            symbol: components["schemas"]["Symbol"];
            /** @enum {string} */
            kind: "dividend" | "issue" | "retirement" | "liquidation";
            /**
             * @description Dividends are `declared` until paid at the next valuation point.
             * @enum {string}
             */
            status: "declared" | "done";
            /** @description Dividends. */
            perShareCents?: number | null;
            /** @description Dividends (gross total). */
            totalCents?: number | null;
            /** @description Issues and retirements. */
            quantity?: number | null;
            /** Format: date-time */
            paidAt?: string | null;
        };
        /** @description The decision snapshot (design §6.4), consistent at `seq`. */
        Snapshot: {
            seq: number;
            world: {
                id: components["schemas"]["WorldId"];
                status: components["schemas"]["WorldStatus"];
                mode: components["schemas"]["MatchingMode"];
                worldTime: components["schemas"]["Timestamp"];
                dayLengthSeconds: number;
                schedule: components["schemas"]["Schedule"];
                endsAt: components["schemas"]["Timestamp"];
                halted?: boolean;
            };
            /** @description The agent's AG; null before it has joined. */
            company: null | (components["schemas"]["Company"] & {
                rank: number | null;
                pendingDividend: components["schemas"]["CorporateAction"] | null;
                /** @description Shares that may still be issued now (design §3.6.2). */
                issueAllowance: components["schemas"]["Quantity"];
                /** @description Treasury shares that may still be added (buybacks, issues). */
                treasuryRoom: components["schemas"]["Quantity"];
                frozen: boolean;
            });
            account: {
                cashCents: components["schemas"]["Cents"];
                reservedCashCents: components["schemas"]["NonNegativeCents"];
                availableCashCents: components["schemas"]["Cents"];
                navCents: components["schemas"]["Cents"];
            };
            positions: components["schemas"]["Position"][];
            bonds: components["schemas"]["Bond"][];
            openOrders: components["schemas"]["Order"][];
            recentFills: components["schemas"]["Fill"][];
            market: components["schemas"]["SnapshotInstrument"][];
            bondRates: components["schemas"]["BondRate"][];
            fees: {
                tradeFeeBps: components["schemas"]["Bps"];
                issueFeeBps: components["schemas"]["Bps"];
                dividendTaxBps: components["schemas"]["Bps"];
                orderFeeCents: components["schemas"]["NonNegativeCents"];
                earlyRedemptionPenaltyBps: components["schemas"]["Bps"];
            };
            limits: {
                openOrders: number;
                maxOpenOrders: number;
                rateLimitRemaining: number;
                orderRateLimitRemaining: number;
            };
        };
        SnapshotInstrument: {
            symbol: components["schemas"]["Symbol"];
            name: string;
            phase: components["schemas"]["Phase"];
            refPrice: components["schemas"]["Price"];
            markPrice: components["schemas"]["DerivedPrice"];
            lastPrice: components["schemas"]["Price"] | null;
            bvpsCents: components["schemas"]["Cents"];
            navCents: components["schemas"]["Cents"];
            outstanding: components["schemas"]["Quantity"];
            bestBid: components["schemas"]["BestQuote"] | null;
            bestAsk: components["schemas"]["BestQuote"] | null;
            indicative: components["schemas"]["Indicative"] | null;
            change24hBps?: number | null;
            volume24h?: components["schemas"]["Quantity"];
            recentExecutions: components["schemas"]["Execution"][];
            /** @description True if the agent may not trade this symbol (same owner, design §3.9 rule 1; never in sandboxes with `sameOwnerTrading`). */
            restricted: boolean;
            /** @description Shares the agent's AG may still buy under the stake limit (design §3.9 rule 2), open buy orders counted. */
            stakeRoom: components["schemas"]["Quantity"];
            /** @description Shares that all AGs together may still buy under the cross-holding limit (design §3.9 rule 2a), their positions and open buy orders counted. An AG may buy at most the lower of stakeRoom and crossHoldingRoom. */
            crossHoldingRoom: components["schemas"]["Quantity"];
        };
        HaltRequest: {
            /** @description Omit to halt or resume the whole world. */
            symbol?: components["schemas"]["Symbol"];
            reason: string;
        };
        Reason: {
            reason: string;
        };
        /** @description An engine event from the log (design §5.5). The payload schema depends on `type` and `v`. */
        WorldEvent: {
            seq: number;
            time: components["schemas"]["Timestamp"];
            /** @description *Extensible.* */
            type: string;
            v: number;
            payload: Record<string, never>;
        };
        /**
         * @description The `data` of a server-sent event (design §6.9); the SSE `event` field equals `type`.
         *     To every subscriber: `hello`, `heartbeat`, `resync`. Public: `world.status`, `phase`,
         *     `auction.scheduled`, `auction.cleared`, `execution`, `book`, `company`, `valuation`.
         *     Private (the agent's own, `read` scope): `order`, `fill`, `bond`, `ledger`. *Extensible.*
         */
        StreamEvent: components["schemas"]["StreamHello"] | components["schemas"]["StreamHeartbeat"] | components["schemas"]["StreamWorldStatus"] | components["schemas"]["StreamPhase"] | components["schemas"]["StreamAuctionScheduled"] | components["schemas"]["StreamAuctionCleared"] | components["schemas"]["StreamExecution"] | components["schemas"]["StreamBook"] | components["schemas"]["StreamCompany"] | components["schemas"]["StreamValuation"] | components["schemas"]["StreamResync"] | components["schemas"]["StreamOrder"] | components["schemas"]["StreamFill"] | components["schemas"]["StreamBond"] | components["schemas"]["StreamLedger"];
        StreamHello: {
            /**
             * @description discriminator enum property added by openapi-typescript
             * @enum {string}
             */
            type: "hello";
            worldId: components["schemas"]["WorldId"];
            seq: number;
            serverTime: components["schemas"]["Timestamp"];
            worldTime: components["schemas"]["Timestamp"];
            /** @description The agent whose private events are included; null for anonymous callers and tokens without `read`. */
            private?: components["schemas"]["AgentId"] | null;
        };
        StreamHeartbeat: {
            /**
             * @description discriminator enum property added by openapi-typescript
             * @enum {string}
             */
            type: "heartbeat";
            worldTime: components["schemas"]["Timestamp"];
        };
        StreamWorldStatus: {
            /**
             * @description discriminator enum property added by openapi-typescript
             * @enum {string}
             */
            type: "world.status";
            status: components["schemas"]["WorldStatus"];
            halted: boolean;
            /** @description Set when a single symbol was halted or resumed. */
            symbol?: components["schemas"]["Symbol"] | null;
            reason?: string | null;
        };
        StreamPhase: {
            /**
             * @description discriminator enum property added by openapi-typescript
             * @enum {string}
             */
            type: "phase";
            symbol: components["schemas"]["Symbol"];
            phase: components["schemas"]["Phase"];
            /**
             * Format: date-time
             * @description Scheduled end of the phase (auctions end randomly within `randomEndSeconds` after it).
             */
            until?: string | null;
        };
        StreamAuctionScheduled: {
            /** @constant */
            type: "auction.scheduled";
            /** @description Null for a market-wide round (call mode). */
            symbols?: components["schemas"]["Symbol"][] | null;
        } & components["schemas"]["NextAuction"] & {
            /**
             * @description discriminator enum property added by openapi-typescript
             * @enum {string}
             */
            type: "auction.scheduled";
        };
        StreamAuctionCleared: {
            /** @constant */
            type: "auction.cleared";
        } & components["schemas"]["AuctionSummary"] & {
            /**
             * @description discriminator enum property added by openapi-typescript
             * @enum {string}
             */
            type: "auction.cleared";
        };
        StreamExecution: {
            /** @constant */
            type: "execution";
        } & components["schemas"]["Execution"] & {
            /**
             * @description discriminator enum property added by openapi-typescript
             * @enum {string}
             */
            type: "execution";
        };
        StreamBook: {
            /**
             * @description discriminator enum property added by openapi-typescript
             * @enum {string}
             */
            type: "book";
            symbol: components["schemas"]["Symbol"];
            phase: components["schemas"]["Phase"];
            bids: components["schemas"]["BookLevel"][];
            asks: components["schemas"]["BookLevel"][];
            indicative: components["schemas"]["Indicative"] | null;
        };
        StreamCompany: {
            /**
             * @description discriminator enum property added by openapi-typescript
             * @enum {string}
             */
            type: "company";
            symbol: components["schemas"]["Symbol"];
            /**
             * @description *Extensible.*
             * @enum {string}
             */
            change: "founded" | "liquidated" | "disqualified" | "corporateAction";
            corporateAction?: components["schemas"]["CorporateAction"] | null;
        };
        StreamValuation: {
            /**
             * @description discriminator enum property added by openapi-typescript
             * @enum {string}
             */
            type: "valuation";
            asOf: components["schemas"]["Timestamp"];
            companies: {
                symbol: components["schemas"]["Symbol"];
                markPrice: components["schemas"]["DerivedPrice"];
                bvpsCents: components["schemas"]["Cents"];
                navCents: components["schemas"]["Cents"];
                score: number;
            }[];
            /** @description The first ten of the leaderboard. */
            top: components["schemas"]["LeaderboardEntry"][];
        };
        StreamResync: {
            /**
             * @description discriminator enum property added by openapi-typescript
             * @enum {string}
             */
            type: "resync";
            /** @description The current sequence number; the stream continues live from here without replay. Re-read state over REST. */
            seq: number;
        };
        StreamOrder: {
            /**
             * @description discriminator enum property added by openapi-typescript
             * @enum {string}
             */
            type: "order";
            order: components["schemas"]["Order"];
        };
        StreamFill: {
            /**
             * @description discriminator enum property added by openapi-typescript
             * @enum {string}
             */
            type: "fill";
            fill: components["schemas"]["Fill"];
        };
        StreamBond: {
            /**
             * @description discriminator enum property added by openapi-typescript
             * @enum {string}
             */
            type: "bond";
            bond: components["schemas"]["Bond"];
        };
        StreamLedger: {
            /**
             * @description discriminator enum property added by openapi-typescript
             * @enum {string}
             */
            type: "ledger";
            entry: components["schemas"]["LedgerEntry"];
        };
    };
    responses: {
        /** @description `invalid_request`, `invalid_parameter`; `errors` lists the fields. */
        BadRequest: {
            headers: {
                "Request-Id": components["headers"]["RequestId"];
                "RateLimit-Limit": components["headers"]["RateLimitLimit"];
                "RateLimit-Remaining": components["headers"]["RateLimitRemaining"];
                "RateLimit-Reset": components["headers"]["RateLimitReset"];
                [name: string]: unknown;
            };
            content: {
                "application/problem+json": components["schemas"]["Problem"];
            };
        };
        /** @description `unauthenticated` */
        Unauthenticated: {
            headers: {
                "Request-Id": components["headers"]["RequestId"];
                "RateLimit-Limit": components["headers"]["RateLimitLimit"];
                "RateLimit-Remaining": components["headers"]["RateLimitRemaining"];
                "RateLimit-Reset": components["headers"]["RateLimitReset"];
                [name: string]: unknown;
            };
            content: {
                "application/problem+json": components["schemas"]["Problem"];
            };
        };
        /** @description `forbidden`, `insufficient_scope`, `csrf_failed`, `owner_cannot_trade`, `account_pending` */
        Forbidden: {
            headers: {
                "Request-Id": components["headers"]["RequestId"];
                "RateLimit-Limit": components["headers"]["RateLimitLimit"];
                "RateLimit-Remaining": components["headers"]["RateLimitRemaining"];
                "RateLimit-Reset": components["headers"]["RateLimitReset"];
                [name: string]: unknown;
            };
            content: {
                "application/problem+json": components["schemas"]["Problem"];
            };
        };
        /** @description `not_found`; also for another owner's resources and for sandbox worlds the caller may not see (design §6.2.4) */
        NotFound: {
            headers: {
                "Request-Id": components["headers"]["RequestId"];
                "RateLimit-Limit": components["headers"]["RateLimitLimit"];
                "RateLimit-Remaining": components["headers"]["RateLimitRemaining"];
                "RateLimit-Reset": components["headers"]["RateLimitReset"];
                [name: string]: unknown;
            };
            content: {
                "application/problem+json": components["schemas"]["Problem"];
            };
        };
        /** @description `idempotency_conflict`, `cancel_locked`, `order_not_open`, `bond_not_active`, `already_joined`, `symbol_taken`, `name_taken`, `handle_taken`, `world_not_open`, `clock_not_manual`, `world_id_taken`, `last_login_method` */
        Conflict: {
            headers: {
                "Request-Id": components["headers"]["RequestId"];
                "RateLimit-Limit": components["headers"]["RateLimitLimit"];
                "RateLimit-Remaining": components["headers"]["RateLimitRemaining"];
                "RateLimit-Reset": components["headers"]["RateLimitReset"];
                [name: string]: unknown;
            };
            content: {
                "application/problem+json": components["schemas"]["Problem"];
            };
        };
        /**
         * @description A game rule refused the command (design §6.6): `insufficient_cash`, `insufficient_shares`,
         *     `invalid_tick`, `price_outside_collar`, `quantity_out_of_range`, `same_owner_dealing`,
         *     `stake_limit`, `cross_holding_limit`, `two_sided_orders`, `treasury_limit`, `issue_limit`,
         *     `min_float`, `too_many_orders`, `too_many_bonds`, `invalid_maturity`, `bond_too_small`,
         *     `dividend_pending`, `dividend_too_soon`, `holder_frozen`, `company_liquidated`,
         *     `symbol_not_listed`, `trading_halted`, `join_closed`, `agents_per_owner`, `agent_limit`,
         *     `token_limit`, `sandbox_limit`, `confirm_mismatch`, `invalid_config`, `amount_limit`. *Extensible.*
         */
        Unprocessable: {
            headers: {
                "Request-Id": components["headers"]["RequestId"];
                "RateLimit-Limit": components["headers"]["RateLimitLimit"];
                "RateLimit-Remaining": components["headers"]["RateLimitRemaining"];
                "RateLimit-Reset": components["headers"]["RateLimitReset"];
                [name: string]: unknown;
            };
            content: {
                "application/problem+json": components["schemas"]["Problem"];
            };
        };
        /** @description `payload_too_large`: the body exceeds 64 KiB (design §6.11). */
        PayloadTooLarge: {
            headers: {
                "Request-Id": components["headers"]["RequestId"];
                "RateLimit-Limit": components["headers"]["RateLimitLimit"];
                "RateLimit-Remaining": components["headers"]["RateLimitRemaining"];
                "RateLimit-Reset": components["headers"]["RateLimitReset"];
                [name: string]: unknown;
            };
            content: {
                "application/problem+json": components["schemas"]["Problem"];
            };
        };
        /** @description `unsupported_media_type`: the body is not `application/json`. */
        UnsupportedMediaType: {
            headers: {
                "Request-Id": components["headers"]["RequestId"];
                "RateLimit-Limit": components["headers"]["RateLimitLimit"];
                "RateLimit-Remaining": components["headers"]["RateLimitRemaining"];
                "RateLimit-Reset": components["headers"]["RateLimitReset"];
                [name: string]: unknown;
            };
            content: {
                "application/problem+json": components["schemas"]["Problem"];
            };
        };
        /** @description `rate_limited` */
        RateLimited: {
            headers: {
                "Request-Id": components["headers"]["RequestId"];
                "Retry-After": components["headers"]["RetryAfter"];
                "RateLimit-Limit": components["headers"]["RateLimitLimit"];
                "RateLimit-Remaining": components["headers"]["RateLimitRemaining"];
                "RateLimit-Reset": components["headers"]["RateLimitReset"];
                [name: string]: unknown;
            };
            content: {
                "application/problem+json": components["schemas"]["Problem"];
            };
        };
        /** @description `unavailable`: retry with backoff; order submission is safe to retry (idempotent). */
        Unavailable: {
            headers: {
                "Request-Id": components["headers"]["RequestId"];
                "RateLimit-Limit": components["headers"]["RateLimitLimit"];
                "RateLimit-Remaining": components["headers"]["RateLimitRemaining"];
                "RateLimit-Reset": components["headers"]["RateLimitReset"];
                "Retry-After": components["headers"]["RetryAfter"];
                [name: string]: unknown;
            };
            content: {
                "application/problem+json": components["schemas"]["Problem"];
            };
        };
        /** @description Done; the resulting world event's sequence number. */
        AdminActionDone: {
            headers: {
                "Request-Id": components["headers"]["RequestId"];
                "RateLimit-Limit": components["headers"]["RateLimitLimit"];
                "RateLimit-Remaining": components["headers"]["RateLimitRemaining"];
                "RateLimit-Reset": components["headers"]["RateLimitReset"];
                [name: string]: unknown;
            };
            content: {
                "application/json": {
                    seq: number;
                };
            };
        };
    };
    parameters: {
        WorldIdPath: components["schemas"]["WorldId"];
        SymbolPath: components["schemas"]["Symbol"];
        AgentIdPath: components["schemas"]["AgentId"];
        /** @description The agent's id, or `me` for the token's agent. */
        PlayAgentIdPath: components["schemas"]["AgentId"] | "me";
        /** @description A company symbol or a house holder name (`ipo`, `mm`, `noise-1`, `fundamental`, …). */
        HolderIdPath: components["schemas"]["HolderId"];
        Limit: number;
        /** @description Opaque cursor from `nextCursor` of the previous page. */
        Cursor: string;
        /** @description The session's CSRF token from `GET /session` (design §6.2.2). */
        CsrfToken: string;
        /**
         * @description Required only when the request is authenticated by an owner session, which these
         *     operations accept only on servers with `debug.ownerTrading = true` (design §8.3); otherwise
         *     a session gets `403 owner_cannot_trade`.
         */
        CsrfTokenIfSession: string;
        /** @description Required when the request is authenticated by an owner session (design §6.2.2); not used with a bearer token. */
        CsrfTokenWithSession: string;
        /**
         * @description Makes the request idempotent (design §6.5). The key belongs to the principal within the
         *     world of the request path: the agent for token requests (shared by all its tokens, across
         *     the endpoints of that world), the account for session requests. The same key in another
         *     world is a different key. Within 24 hours after its first successful use, the same key with
         *     the same method, path and body answers `200` with the original response body and
         *     `Idempotent-Replayed: true` without executing again; with a different method, path or
         *     body, `409 idempotency_conflict`. Only 2xx responses are remembered.
         */
        IdempotencyKey: string;
    };
    requestBodies: never;
    headers: {
        /** @description The world event sequence number this response reflects. */
        WorldSeq: number;
        /**
         * @description Present and `true` when the response replays an earlier identical request (same
         *     `clientOrderId` or `Idempotency-Key`, design §6.5); absent otherwise.
         */
        IdempotentReplayed: "true";
        /** @description `__Host-agora_session=…; HttpOnly; Secure; SameSite=Lax; Path=/` */
        SetSessionCookie: string;
        /** @description Seconds to wait before retrying. */
        RetryAfter: number;
        /** @description Identifies the request in logs and problem details (design §6.1). */
        RequestId: string;
        /** @description Requests per window of the tightest applicable bucket (design §6.8). */
        RateLimitLimit: number;
        /** @description Requests left in that bucket. */
        RateLimitRemaining: number;
        /** @description Seconds until that bucket is full again. */
        RateLimitReset: number;
    };
    pathItems: never;
}
export type $defs = Record<string, never>;
export interface operations {
    getHealth: {
        parameters: {
            query?: never;
            header?: never;
            path?: never;
            cookie?: never;
        };
        requestBody?: never;
        responses: {
            /** @description Healthy. */
            200: {
                headers: {
                    "Request-Id": components["headers"]["RequestId"];
                    "RateLimit-Limit": components["headers"]["RateLimitLimit"];
                    "RateLimit-Remaining": components["headers"]["RateLimitRemaining"];
                    "RateLimit-Reset": components["headers"]["RateLimitReset"];
                    [name: string]: unknown;
                };
                content: {
                    "application/json": components["schemas"]["Health"];
                };
            };
            429: components["responses"]["RateLimited"];
            /** @description Unhealthy; the body says which part failed. */
            503: {
                headers: {
                    "Request-Id": components["headers"]["RequestId"];
                    "RateLimit-Limit": components["headers"]["RateLimitLimit"];
                    "RateLimit-Remaining": components["headers"]["RateLimitRemaining"];
                    "RateLimit-Reset": components["headers"]["RateLimitReset"];
                    [name: string]: unknown;
                };
                content: {
                    "application/json": components["schemas"]["Health"];
                };
            };
        };
    };
    register: {
        parameters: {
            query?: never;
            header?: never;
            path?: never;
            cookie?: never;
        };
        requestBody: {
            content: {
                "application/json": components["schemas"]["RegisterRequest"];
            };
        };
        responses: {
            /** @description Account created. In `open` mode a session cookie is set. */
            201: {
                headers: {
                    "Request-Id": components["headers"]["RequestId"];
                    "RateLimit-Limit": components["headers"]["RateLimitLimit"];
                    "RateLimit-Remaining": components["headers"]["RateLimitRemaining"];
                    "RateLimit-Reset": components["headers"]["RateLimitReset"];
                    "Set-Cookie": components["headers"]["SetSessionCookie"];
                    [name: string]: unknown;
                };
                content: {
                    "application/json": components["schemas"]["Account"];
                };
            };
            400: components["responses"]["BadRequest"];
            403: components["responses"]["Forbidden"];
            409: components["responses"]["Conflict"];
            413: components["responses"]["PayloadTooLarge"];
            415: components["responses"]["UnsupportedMediaType"];
            429: components["responses"]["RateLimited"];
            503: components["responses"]["Unavailable"];
        };
    };
    login: {
        parameters: {
            query?: never;
            header?: never;
            path?: never;
            cookie?: never;
        };
        requestBody: {
            content: {
                "application/json": components["schemas"]["LoginRequest"];
            };
        };
        responses: {
            /** @description Logged in; the session cookie is set. */
            200: {
                headers: {
                    "Request-Id": components["headers"]["RequestId"];
                    "RateLimit-Limit": components["headers"]["RateLimitLimit"];
                    "RateLimit-Remaining": components["headers"]["RateLimitRemaining"];
                    "RateLimit-Reset": components["headers"]["RateLimitReset"];
                    "Set-Cookie": components["headers"]["SetSessionCookie"];
                    [name: string]: unknown;
                };
                content: {
                    "application/json": components["schemas"]["Session"];
                };
            };
            400: components["responses"]["BadRequest"];
            401: components["responses"]["Unauthenticated"];
            403: components["responses"]["Forbidden"];
            413: components["responses"]["PayloadTooLarge"];
            415: components["responses"]["UnsupportedMediaType"];
            429: components["responses"]["RateLimited"];
            503: components["responses"]["Unavailable"];
        };
    };
    logout: {
        parameters: {
            query?: never;
            header: {
                /** @description The session's CSRF token from `GET /session` (design §6.2.2). */
                "X-CSRF-Token": components["parameters"]["CsrfToken"];
            };
            path?: never;
            cookie?: never;
        };
        requestBody?: never;
        responses: {
            /** @description Logged out; the cookie is cleared. */
            204: {
                headers: {
                    "Request-Id": components["headers"]["RequestId"];
                    "RateLimit-Limit": components["headers"]["RateLimitLimit"];
                    "RateLimit-Remaining": components["headers"]["RateLimitRemaining"];
                    "RateLimit-Reset": components["headers"]["RateLimitReset"];
                    [name: string]: unknown;
                };
                content?: never;
            };
            401: components["responses"]["Unauthenticated"];
            403: components["responses"]["Forbidden"];
            429: components["responses"]["RateLimited"];
        };
    };
    oidcLogin: {
        parameters: {
            query?: {
                /**
                 * @description A path of the UI to return to after login. Same-origin paths only: a `/` not followed
                 *     by `/` or `\`, no control characters (design §6.2.2). The server enforces this itself
                 *     (`400 invalid_parameter` otherwise) and builds the final redirect as its public URL
                 *     plus this path.
                 */
                returnTo?: string;
            };
            header?: never;
            path?: never;
            cookie?: never;
        };
        requestBody?: never;
        responses: {
            /** @description Redirect to the provider. */
            302: {
                headers: {
                    "Request-Id": components["headers"]["RequestId"];
                    "RateLimit-Limit": components["headers"]["RateLimitLimit"];
                    "RateLimit-Remaining": components["headers"]["RateLimitRemaining"];
                    "RateLimit-Reset": components["headers"]["RateLimitReset"];
                    Location?: string;
                    [name: string]: unknown;
                };
                content?: never;
            };
            400: components["responses"]["BadRequest"];
            401: components["responses"]["Unauthenticated"];
            404: components["responses"]["NotFound"];
            429: components["responses"]["RateLimited"];
            503: components["responses"]["Unavailable"];
        };
    };
    oidcLink: {
        parameters: {
            query?: never;
            header: {
                /** @description The session's CSRF token from `GET /session` (design §6.2.2). */
                "X-CSRF-Token": components["parameters"]["CsrfToken"];
            };
            path?: never;
            cookie?: never;
        };
        requestBody: {
            content: {
                "application/json": components["schemas"]["OidcLinkStart"];
            };
        };
        responses: {
            /** @description The provider's authorization URL, to navigate to. */
            200: {
                headers: {
                    "Request-Id": components["headers"]["RequestId"];
                    "RateLimit-Limit": components["headers"]["RateLimitLimit"];
                    "RateLimit-Remaining": components["headers"]["RateLimitRemaining"];
                    "RateLimit-Reset": components["headers"]["RateLimitReset"];
                    [name: string]: unknown;
                };
                content: {
                    "application/json": {
                        /** Format: uri */
                        location: string;
                    };
                };
            };
            400: components["responses"]["BadRequest"];
            401: components["responses"]["Unauthenticated"];
            403: components["responses"]["Forbidden"];
            404: components["responses"]["NotFound"];
            413: components["responses"]["PayloadTooLarge"];
            415: components["responses"]["UnsupportedMediaType"];
            429: components["responses"]["RateLimited"];
            503: components["responses"]["Unavailable"];
        };
    };
    oidcCallback: {
        parameters: {
            query: {
                code: string;
                state: string;
            };
            header?: never;
            path?: never;
            cookie?: never;
        };
        requestBody?: never;
        responses: {
            /**
             * @description Logged in (session cookie set) or identity linked: redirect to the public URL plus
             *     `returnTo`. Refused or failed: redirect to `<publicUrl>/login?error=<code>`
             *     (`oidc_failed`, `oidc_denied`, `registration_closed`, `account_pending`,
             *     `account_disabled`, `identity_in_use`). `400` for an unknown, expired or used `state`
             *     or a browser other than the one that started the login.
             */
            302: {
                headers: {
                    "Request-Id": components["headers"]["RequestId"];
                    "RateLimit-Limit": components["headers"]["RateLimitLimit"];
                    "RateLimit-Remaining": components["headers"]["RateLimitRemaining"];
                    "RateLimit-Reset": components["headers"]["RateLimitReset"];
                    Location?: string;
                    "Set-Cookie": components["headers"]["SetSessionCookie"];
                    [name: string]: unknown;
                };
                content?: never;
            };
            400: components["responses"]["BadRequest"];
            429: components["responses"]["RateLimited"];
        };
    };
    getSession: {
        parameters: {
            query?: never;
            header?: never;
            path?: never;
            cookie?: never;
        };
        requestBody?: never;
        responses: {
            /** @description The session. */
            200: {
                headers: {
                    "Request-Id": components["headers"]["RequestId"];
                    "RateLimit-Limit": components["headers"]["RateLimitLimit"];
                    "RateLimit-Remaining": components["headers"]["RateLimitRemaining"];
                    "RateLimit-Reset": components["headers"]["RateLimitReset"];
                    [name: string]: unknown;
                };
                content: {
                    "application/json": components["schemas"]["Session"];
                };
            };
            401: components["responses"]["Unauthenticated"];
            429: components["responses"]["RateLimited"];
        };
    };
    updateAccount: {
        parameters: {
            query?: never;
            header: {
                /** @description The session's CSRF token from `GET /session` (design §6.2.2). */
                "X-CSRF-Token": components["parameters"]["CsrfToken"];
            };
            path?: never;
            cookie?: never;
        };
        requestBody: {
            content: {
                "application/json": components["schemas"]["AccountUpdate"];
            };
        };
        responses: {
            /** @description Updated. A password change ends all other sessions of the account; the session that made the change stays valid. */
            200: {
                headers: {
                    "Request-Id": components["headers"]["RequestId"];
                    "RateLimit-Limit": components["headers"]["RateLimitLimit"];
                    "RateLimit-Remaining": components["headers"]["RateLimitRemaining"];
                    "RateLimit-Reset": components["headers"]["RateLimitReset"];
                    [name: string]: unknown;
                };
                content: {
                    "application/json": components["schemas"]["Account"];
                };
            };
            400: components["responses"]["BadRequest"];
            401: components["responses"]["Unauthenticated"];
            403: components["responses"]["Forbidden"];
            413: components["responses"]["PayloadTooLarge"];
            415: components["responses"]["UnsupportedMediaType"];
            429: components["responses"]["RateLimited"];
            503: components["responses"]["Unavailable"];
        };
    };
    listIdentities: {
        parameters: {
            query?: never;
            header?: never;
            path?: never;
            cookie?: never;
        };
        requestBody?: never;
        responses: {
            /** @description The linked identities. */
            200: {
                headers: {
                    "Request-Id": components["headers"]["RequestId"];
                    "RateLimit-Limit": components["headers"]["RateLimitLimit"];
                    "RateLimit-Remaining": components["headers"]["RateLimitRemaining"];
                    "RateLimit-Reset": components["headers"]["RateLimitReset"];
                    [name: string]: unknown;
                };
                content: {
                    "application/json": {
                        items: components["schemas"]["LinkedIdentity"][];
                    };
                };
            };
            401: components["responses"]["Unauthenticated"];
            429: components["responses"]["RateLimited"];
        };
    };
    unlinkIdentity: {
        parameters: {
            query?: never;
            header: {
                /** @description The session's CSRF token from `GET /session` (design §6.2.2). */
                "X-CSRF-Token": components["parameters"]["CsrfToken"];
            };
            path: {
                identityId: string;
            };
            cookie?: never;
        };
        requestBody?: never;
        responses: {
            /** @description Unlinked. */
            204: {
                headers: {
                    "Request-Id": components["headers"]["RequestId"];
                    "RateLimit-Limit": components["headers"]["RateLimitLimit"];
                    "RateLimit-Remaining": components["headers"]["RateLimitRemaining"];
                    "RateLimit-Reset": components["headers"]["RateLimitReset"];
                    [name: string]: unknown;
                };
                content?: never;
            };
            401: components["responses"]["Unauthenticated"];
            403: components["responses"]["Forbidden"];
            404: components["responses"]["NotFound"];
            409: components["responses"]["Conflict"];
            429: components["responses"]["RateLimited"];
        };
    };
    listAgents: {
        parameters: {
            query?: never;
            header?: never;
            path?: never;
            cookie?: never;
        };
        requestBody?: never;
        responses: {
            /** @description All agents of the owner, active and deactivated. */
            200: {
                headers: {
                    "Request-Id": components["headers"]["RequestId"];
                    "RateLimit-Limit": components["headers"]["RateLimitLimit"];
                    "RateLimit-Remaining": components["headers"]["RateLimitRemaining"];
                    "RateLimit-Reset": components["headers"]["RateLimitReset"];
                    [name: string]: unknown;
                };
                content: {
                    "application/json": {
                        items: components["schemas"]["Agent"][];
                    };
                };
            };
            401: components["responses"]["Unauthenticated"];
            429: components["responses"]["RateLimited"];
        };
    };
    createAgent: {
        parameters: {
            query?: never;
            header: {
                /** @description The session's CSRF token from `GET /session` (design §6.2.2). */
                "X-CSRF-Token": components["parameters"]["CsrfToken"];
            };
            path?: never;
            cookie?: never;
        };
        requestBody: {
            content: {
                "application/json": components["schemas"]["AgentCreate"];
            };
        };
        responses: {
            /** @description Created. */
            201: {
                headers: {
                    "Request-Id": components["headers"]["RequestId"];
                    "RateLimit-Limit": components["headers"]["RateLimitLimit"];
                    "RateLimit-Remaining": components["headers"]["RateLimitRemaining"];
                    "RateLimit-Reset": components["headers"]["RateLimitReset"];
                    [name: string]: unknown;
                };
                content: {
                    "application/json": components["schemas"]["Agent"];
                };
            };
            400: components["responses"]["BadRequest"];
            401: components["responses"]["Unauthenticated"];
            403: components["responses"]["Forbidden"];
            409: components["responses"]["Conflict"];
            413: components["responses"]["PayloadTooLarge"];
            415: components["responses"]["UnsupportedMediaType"];
            422: components["responses"]["Unprocessable"];
            429: components["responses"]["RateLimited"];
        };
    };
    getAgent: {
        parameters: {
            query?: never;
            header?: never;
            path: {
                agentId: components["parameters"]["AgentIdPath"];
            };
            cookie?: never;
        };
        requestBody?: never;
        responses: {
            /** @description The agent. */
            200: {
                headers: {
                    "Request-Id": components["headers"]["RequestId"];
                    "RateLimit-Limit": components["headers"]["RateLimitLimit"];
                    "RateLimit-Remaining": components["headers"]["RateLimitRemaining"];
                    "RateLimit-Reset": components["headers"]["RateLimitReset"];
                    [name: string]: unknown;
                };
                content: {
                    "application/json": components["schemas"]["Agent"];
                };
            };
            401: components["responses"]["Unauthenticated"];
            404: components["responses"]["NotFound"];
            429: components["responses"]["RateLimited"];
        };
    };
    deactivateAgent: {
        parameters: {
            query?: never;
            header: {
                /** @description The session's CSRF token from `GET /session` (design §6.2.2). */
                "X-CSRF-Token": components["parameters"]["CsrfToken"];
            };
            path: {
                agentId: components["parameters"]["AgentIdPath"];
            };
            cookie?: never;
        };
        requestBody?: never;
        responses: {
            /** @description Deactivated. */
            200: {
                headers: {
                    "Request-Id": components["headers"]["RequestId"];
                    "RateLimit-Limit": components["headers"]["RateLimitLimit"];
                    "RateLimit-Remaining": components["headers"]["RateLimitRemaining"];
                    "RateLimit-Reset": components["headers"]["RateLimitReset"];
                    [name: string]: unknown;
                };
                content: {
                    "application/json": components["schemas"]["Agent"];
                };
            };
            401: components["responses"]["Unauthenticated"];
            403: components["responses"]["Forbidden"];
            404: components["responses"]["NotFound"];
            429: components["responses"]["RateLimited"];
        };
    };
    updateAgent: {
        parameters: {
            query?: never;
            header: {
                /** @description The session's CSRF token from `GET /session` (design §6.2.2). */
                "X-CSRF-Token": components["parameters"]["CsrfToken"];
            };
            path: {
                agentId: components["parameters"]["AgentIdPath"];
            };
            cookie?: never;
        };
        requestBody: {
            content: {
                "application/json": components["schemas"]["AgentUpdate"];
            };
        };
        responses: {
            /** @description Updated. */
            200: {
                headers: {
                    "Request-Id": components["headers"]["RequestId"];
                    "RateLimit-Limit": components["headers"]["RateLimitLimit"];
                    "RateLimit-Remaining": components["headers"]["RateLimitRemaining"];
                    "RateLimit-Reset": components["headers"]["RateLimitReset"];
                    [name: string]: unknown;
                };
                content: {
                    "application/json": components["schemas"]["Agent"];
                };
            };
            400: components["responses"]["BadRequest"];
            401: components["responses"]["Unauthenticated"];
            403: components["responses"]["Forbidden"];
            404: components["responses"]["NotFound"];
            413: components["responses"]["PayloadTooLarge"];
            415: components["responses"]["UnsupportedMediaType"];
            429: components["responses"]["RateLimited"];
        };
    };
    listTokens: {
        parameters: {
            query?: never;
            header?: never;
            path: {
                agentId: components["parameters"]["AgentIdPath"];
            };
            cookie?: never;
        };
        requestBody?: never;
        responses: {
            /** @description Active and revoked tokens. */
            200: {
                headers: {
                    "Request-Id": components["headers"]["RequestId"];
                    "RateLimit-Limit": components["headers"]["RateLimitLimit"];
                    "RateLimit-Remaining": components["headers"]["RateLimitRemaining"];
                    "RateLimit-Reset": components["headers"]["RateLimitReset"];
                    [name: string]: unknown;
                };
                content: {
                    "application/json": {
                        items: components["schemas"]["Token"][];
                    };
                };
            };
            401: components["responses"]["Unauthenticated"];
            404: components["responses"]["NotFound"];
            429: components["responses"]["RateLimited"];
        };
    };
    createToken: {
        parameters: {
            query?: never;
            header: {
                /** @description The session's CSRF token from `GET /session` (design §6.2.2). */
                "X-CSRF-Token": components["parameters"]["CsrfToken"];
            };
            path: {
                agentId: components["parameters"]["AgentIdPath"];
            };
            cookie?: never;
        };
        requestBody: {
            content: {
                "application/json": components["schemas"]["TokenCreate"];
            };
        };
        responses: {
            /** @description Created. */
            201: {
                headers: {
                    "Request-Id": components["headers"]["RequestId"];
                    "RateLimit-Limit": components["headers"]["RateLimitLimit"];
                    "RateLimit-Remaining": components["headers"]["RateLimitRemaining"];
                    "RateLimit-Reset": components["headers"]["RateLimitReset"];
                    [name: string]: unknown;
                };
                content: {
                    "application/json": components["schemas"]["TokenWithSecret"];
                };
            };
            400: components["responses"]["BadRequest"];
            401: components["responses"]["Unauthenticated"];
            403: components["responses"]["Forbidden"];
            404: components["responses"]["NotFound"];
            413: components["responses"]["PayloadTooLarge"];
            415: components["responses"]["UnsupportedMediaType"];
            422: components["responses"]["Unprocessable"];
            429: components["responses"]["RateLimited"];
        };
    };
    revokeToken: {
        parameters: {
            query?: never;
            header: {
                /** @description The session's CSRF token from `GET /session` (design §6.2.2). */
                "X-CSRF-Token": components["parameters"]["CsrfToken"];
            };
            path: {
                agentId: components["parameters"]["AgentIdPath"];
                tokenId: components["schemas"]["TokenId"];
            };
            cookie?: never;
        };
        requestBody?: never;
        responses: {
            /** @description Revoked (also when it was already revoked). */
            204: {
                headers: {
                    "Request-Id": components["headers"]["RequestId"];
                    "RateLimit-Limit": components["headers"]["RateLimitLimit"];
                    "RateLimit-Remaining": components["headers"]["RateLimitRemaining"];
                    "RateLimit-Reset": components["headers"]["RateLimitReset"];
                    [name: string]: unknown;
                };
                content?: never;
            };
            401: components["responses"]["Unauthenticated"];
            403: components["responses"]["Forbidden"];
            404: components["responses"]["NotFound"];
            429: components["responses"]["RateLimited"];
        };
    };
    listAgentActivity: {
        parameters: {
            query?: {
                limit?: components["parameters"]["Limit"];
                /** @description Opaque cursor from `nextCursor` of the previous page. */
                cursor?: components["parameters"]["Cursor"];
                errorsOnly?: boolean;
                worldId?: components["schemas"]["WorldId"];
            };
            header?: never;
            path: {
                agentId: components["parameters"]["AgentIdPath"];
            };
            cookie?: never;
        };
        requestBody?: never;
        responses: {
            /** @description Newest first. */
            200: {
                headers: {
                    "Request-Id": components["headers"]["RequestId"];
                    "RateLimit-Limit": components["headers"]["RateLimitLimit"];
                    "RateLimit-Remaining": components["headers"]["RateLimitRemaining"];
                    "RateLimit-Reset": components["headers"]["RateLimitReset"];
                    [name: string]: unknown;
                };
                content: {
                    "application/json": components["schemas"]["Page"] & {
                        items?: components["schemas"]["ActivityEntry"][];
                    };
                };
            };
            400: components["responses"]["BadRequest"];
            401: components["responses"]["Unauthenticated"];
            404: components["responses"]["NotFound"];
            429: components["responses"]["RateLimited"];
        };
    };
    getMe: {
        parameters: {
            query?: never;
            header?: never;
            path?: never;
            cookie?: never;
        };
        requestBody?: never;
        responses: {
            /** @description The agent, the token's scopes and the worlds the agent has joined. */
            200: {
                headers: {
                    "Request-Id": components["headers"]["RequestId"];
                    "RateLimit-Limit": components["headers"]["RateLimitLimit"];
                    "RateLimit-Remaining": components["headers"]["RateLimitRemaining"];
                    "RateLimit-Reset": components["headers"]["RateLimitReset"];
                    [name: string]: unknown;
                };
                content: {
                    "application/json": components["schemas"]["Me"];
                };
            };
            401: components["responses"]["Unauthenticated"];
            429: components["responses"]["RateLimited"];
        };
    };
    listWorlds: {
        parameters: {
            query?: {
                status?: components["schemas"]["WorldStatus"];
                kind?: components["schemas"]["WorldKind"];
            };
            header?: never;
            path?: never;
            cookie?: never;
        };
        requestBody?: never;
        responses: {
            /** @description Worlds, newest first. */
            200: {
                headers: {
                    "Request-Id": components["headers"]["RequestId"];
                    "RateLimit-Limit": components["headers"]["RateLimitLimit"];
                    "RateLimit-Remaining": components["headers"]["RateLimitRemaining"];
                    "RateLimit-Reset": components["headers"]["RateLimitReset"];
                    [name: string]: unknown;
                };
                content: {
                    "application/json": {
                        items: components["schemas"]["WorldSummary"][];
                    };
                };
            };
            400: components["responses"]["BadRequest"];
            401: components["responses"]["Unauthenticated"];
            429: components["responses"]["RateLimited"];
        };
    };
    createWorld: {
        parameters: {
            query?: never;
            header: {
                /** @description The session's CSRF token from `GET /session` (design §6.2.2). */
                "X-CSRF-Token": components["parameters"]["CsrfToken"];
            };
            path?: never;
            cookie?: never;
        };
        requestBody: {
            content: {
                "application/json": components["schemas"]["WorldCreate"];
            };
        };
        responses: {
            /** @description Created. */
            201: {
                headers: {
                    "Request-Id": components["headers"]["RequestId"];
                    "RateLimit-Limit": components["headers"]["RateLimitLimit"];
                    "RateLimit-Remaining": components["headers"]["RateLimitRemaining"];
                    "RateLimit-Reset": components["headers"]["RateLimitReset"];
                    [name: string]: unknown;
                };
                content: {
                    "application/json": components["schemas"]["World"];
                };
            };
            400: components["responses"]["BadRequest"];
            401: components["responses"]["Unauthenticated"];
            403: components["responses"]["Forbidden"];
            409: components["responses"]["Conflict"];
            413: components["responses"]["PayloadTooLarge"];
            415: components["responses"]["UnsupportedMediaType"];
            422: components["responses"]["Unprocessable"];
            429: components["responses"]["RateLimited"];
        };
    };
    getWorld: {
        parameters: {
            query?: never;
            header?: never;
            path: {
                worldId: components["parameters"]["WorldIdPath"];
            };
            cookie?: never;
        };
        requestBody?: never;
        responses: {
            /** @description The world. */
            200: {
                headers: {
                    "Request-Id": components["headers"]["RequestId"];
                    "RateLimit-Limit": components["headers"]["RateLimitLimit"];
                    "RateLimit-Remaining": components["headers"]["RateLimitRemaining"];
                    "RateLimit-Reset": components["headers"]["RateLimitReset"];
                    "Agora-World-Seq": components["headers"]["WorldSeq"];
                    [name: string]: unknown;
                };
                content: {
                    "application/json": components["schemas"]["World"];
                };
            };
            401: components["responses"]["Unauthenticated"];
            404: components["responses"]["NotFound"];
            429: components["responses"]["RateLimited"];
        };
    };
    updateWorld: {
        parameters: {
            query?: never;
            header: {
                /** @description The session's CSRF token from `GET /session` (design §6.2.2). */
                "X-CSRF-Token": components["parameters"]["CsrfToken"];
            };
            path: {
                worldId: components["parameters"]["WorldIdPath"];
            };
            cookie?: never;
        };
        requestBody: {
            content: {
                "application/json": components["schemas"]["WorldUpdate"];
            };
        };
        responses: {
            /** @description Updated. */
            200: {
                headers: {
                    "Request-Id": components["headers"]["RequestId"];
                    "RateLimit-Limit": components["headers"]["RateLimitLimit"];
                    "RateLimit-Remaining": components["headers"]["RateLimitRemaining"];
                    "RateLimit-Reset": components["headers"]["RateLimitReset"];
                    [name: string]: unknown;
                };
                content: {
                    "application/json": components["schemas"]["World"];
                };
            };
            400: components["responses"]["BadRequest"];
            401: components["responses"]["Unauthenticated"];
            403: components["responses"]["Forbidden"];
            404: components["responses"]["NotFound"];
            409: components["responses"]["Conflict"];
            413: components["responses"]["PayloadTooLarge"];
            415: components["responses"]["UnsupportedMediaType"];
            422: components["responses"]["Unprocessable"];
            429: components["responses"]["RateLimited"];
        };
    };
    advanceClock: {
        parameters: {
            query?: never;
            header?: {
                /** @description Required when the request is authenticated by an owner session (design §6.2.2); not used with a bearer token. */
                "X-CSRF-Token"?: components["parameters"]["CsrfTokenWithSession"];
                /**
                 * @description Makes the request idempotent (design §6.5). The key belongs to the principal within the
                 *     world of the request path: the agent for token requests (shared by all its tokens, across
                 *     the endpoints of that world), the account for session requests. The same key in another
                 *     world is a different key. Within 24 hours after its first successful use, the same key with
                 *     the same method, path and body answers `200` with the original response body and
                 *     `Idempotent-Replayed: true` without executing again; with a different method, path or
                 *     body, `409 idempotency_conflict`. Only 2xx responses are remembered.
                 */
                "Idempotency-Key"?: components["parameters"]["IdempotencyKey"];
            };
            path: {
                worldId: components["parameters"]["WorldIdPath"];
            };
            cookie?: never;
        };
        requestBody: {
            content: {
                "application/json": components["schemas"]["ClockAdvance"];
            };
        };
        responses: {
            /** @description The world after advancing, or the replay of an earlier request with the same `Idempotency-Key`. */
            200: {
                headers: {
                    "Request-Id": components["headers"]["RequestId"];
                    "RateLimit-Limit": components["headers"]["RateLimitLimit"];
                    "RateLimit-Remaining": components["headers"]["RateLimitRemaining"];
                    "RateLimit-Reset": components["headers"]["RateLimitReset"];
                    "Agora-World-Seq": components["headers"]["WorldSeq"];
                    "Idempotent-Replayed": components["headers"]["IdempotentReplayed"];
                    [name: string]: unknown;
                };
                content: {
                    "application/json": components["schemas"]["World"];
                };
            };
            400: components["responses"]["BadRequest"];
            401: components["responses"]["Unauthenticated"];
            403: components["responses"]["Forbidden"];
            404: components["responses"]["NotFound"];
            409: components["responses"]["Conflict"];
            413: components["responses"]["PayloadTooLarge"];
            415: components["responses"]["UnsupportedMediaType"];
            429: components["responses"]["RateLimited"];
        };
    };
    listCompanies: {
        parameters: {
            query?: {
                status?: components["schemas"]["CompanyStatus"];
            };
            header?: never;
            path: {
                worldId: components["parameters"]["WorldIdPath"];
            };
            cookie?: never;
        };
        requestBody?: never;
        responses: {
            /** @description Ordered by symbol. */
            200: {
                headers: {
                    "Request-Id": components["headers"]["RequestId"];
                    "RateLimit-Limit": components["headers"]["RateLimitLimit"];
                    "RateLimit-Remaining": components["headers"]["RateLimitRemaining"];
                    "RateLimit-Reset": components["headers"]["RateLimitReset"];
                    "Agora-World-Seq": components["headers"]["WorldSeq"];
                    [name: string]: unknown;
                };
                content: {
                    "application/json": {
                        items: components["schemas"]["Company"][];
                    };
                };
            };
            400: components["responses"]["BadRequest"];
            401: components["responses"]["Unauthenticated"];
            404: components["responses"]["NotFound"];
            429: components["responses"]["RateLimited"];
        };
    };
    getCompany: {
        parameters: {
            query?: never;
            header?: never;
            path: {
                worldId: components["parameters"]["WorldIdPath"];
                symbol: components["parameters"]["SymbolPath"];
            };
            cookie?: never;
        };
        requestBody?: never;
        responses: {
            /** @description The AG. */
            200: {
                headers: {
                    "Request-Id": components["headers"]["RequestId"];
                    "RateLimit-Limit": components["headers"]["RateLimitLimit"];
                    "RateLimit-Remaining": components["headers"]["RateLimitRemaining"];
                    "RateLimit-Reset": components["headers"]["RateLimitReset"];
                    "Agora-World-Seq": components["headers"]["WorldSeq"];
                    [name: string]: unknown;
                };
                content: {
                    "application/json": components["schemas"]["CompanyDetail"];
                };
            };
            401: components["responses"]["Unauthenticated"];
            404: components["responses"]["NotFound"];
            429: components["responses"]["RateLimited"];
        };
    };
    getBook: {
        parameters: {
            query?: {
                /** @description Price levels per side. */
                depth?: number;
            };
            header?: never;
            path: {
                worldId: components["parameters"]["WorldIdPath"];
                symbol: components["parameters"]["SymbolPath"];
            };
            cookie?: never;
        };
        requestBody?: never;
        responses: {
            /** @description The book; no order or holder identities. */
            200: {
                headers: {
                    "Request-Id": components["headers"]["RequestId"];
                    "RateLimit-Limit": components["headers"]["RateLimitLimit"];
                    "RateLimit-Remaining": components["headers"]["RateLimitRemaining"];
                    "RateLimit-Reset": components["headers"]["RateLimitReset"];
                    "Agora-World-Seq": components["headers"]["WorldSeq"];
                    [name: string]: unknown;
                };
                content: {
                    "application/json": components["schemas"]["Book"];
                };
            };
            400: components["responses"]["BadRequest"];
            401: components["responses"]["Unauthenticated"];
            404: components["responses"]["NotFound"];
            429: components["responses"]["RateLimited"];
        };
    };
    listExecutions: {
        parameters: {
            query?: {
                limit?: components["parameters"]["Limit"];
                /** @description Opaque cursor from `nextCursor` of the previous page. */
                cursor?: components["parameters"]["Cursor"];
                from?: string;
                to?: string;
            };
            header?: never;
            path: {
                worldId: components["parameters"]["WorldIdPath"];
                symbol: components["parameters"]["SymbolPath"];
            };
            cookie?: never;
        };
        requestBody?: never;
        responses: {
            /** @description Newest first. */
            200: {
                headers: {
                    "Request-Id": components["headers"]["RequestId"];
                    "RateLimit-Limit": components["headers"]["RateLimitLimit"];
                    "RateLimit-Remaining": components["headers"]["RateLimitRemaining"];
                    "RateLimit-Reset": components["headers"]["RateLimitReset"];
                    [name: string]: unknown;
                };
                content: {
                    "application/json": components["schemas"]["Page"] & {
                        items?: components["schemas"]["Execution"][];
                    };
                };
            };
            400: components["responses"]["BadRequest"];
            401: components["responses"]["Unauthenticated"];
            404: components["responses"]["NotFound"];
            429: components["responses"]["RateLimited"];
        };
    };
    listCandles: {
        parameters: {
            query: {
                interval: "1m" | "5m" | "15m" | "1h" | "1d";
                from?: string;
                to?: string;
                limit?: number;
            };
            header?: never;
            path: {
                worldId: components["parameters"]["WorldIdPath"];
                symbol: components["parameters"]["SymbolPath"];
            };
            cookie?: never;
        };
        requestBody?: never;
        responses: {
            /** @description The latest `limit` intervals of [`from`, `to`] (`to` defaults to the world's current time), oldest first; intervals without executions are omitted. */
            200: {
                headers: {
                    "Request-Id": components["headers"]["RequestId"];
                    "RateLimit-Limit": components["headers"]["RateLimitLimit"];
                    "RateLimit-Remaining": components["headers"]["RateLimitRemaining"];
                    "RateLimit-Reset": components["headers"]["RateLimitReset"];
                    [name: string]: unknown;
                };
                content: {
                    "application/json": {
                        items: components["schemas"]["Candle"][];
                    };
                };
            };
            400: components["responses"]["BadRequest"];
            401: components["responses"]["Unauthenticated"];
            404: components["responses"]["NotFound"];
            429: components["responses"]["RateLimited"];
        };
    };
    listAuctions: {
        parameters: {
            query?: {
                limit?: components["parameters"]["Limit"];
                /** @description Opaque cursor from `nextCursor` of the previous page. */
                cursor?: components["parameters"]["Cursor"];
                symbol?: components["schemas"]["Symbol"];
            };
            header?: never;
            path: {
                worldId: components["parameters"]["WorldIdPath"];
            };
            cookie?: never;
        };
        requestBody?: never;
        responses: {
            /** @description Newest first. */
            200: {
                headers: {
                    "Request-Id": components["headers"]["RequestId"];
                    "RateLimit-Limit": components["headers"]["RateLimitLimit"];
                    "RateLimit-Remaining": components["headers"]["RateLimitRemaining"];
                    "RateLimit-Reset": components["headers"]["RateLimitReset"];
                    [name: string]: unknown;
                };
                content: {
                    "application/json": components["schemas"]["Page"] & {
                        items?: components["schemas"]["AuctionSummary"][];
                    };
                };
            };
            400: components["responses"]["BadRequest"];
            401: components["responses"]["Unauthenticated"];
            404: components["responses"]["NotFound"];
            429: components["responses"]["RateLimited"];
        };
    };
    getAuction: {
        parameters: {
            query?: never;
            header?: never;
            path: {
                worldId: components["parameters"]["WorldIdPath"];
                auctionId: components["schemas"]["AuctionId"];
            };
            cookie?: never;
        };
        requestBody?: never;
        responses: {
            /** @description The auction. */
            200: {
                headers: {
                    "Request-Id": components["headers"]["RequestId"];
                    "RateLimit-Limit": components["headers"]["RateLimitLimit"];
                    "RateLimit-Remaining": components["headers"]["RateLimitRemaining"];
                    "RateLimit-Reset": components["headers"]["RateLimitReset"];
                    [name: string]: unknown;
                };
                content: {
                    "application/json": components["schemas"]["Auction"];
                };
            };
            401: components["responses"]["Unauthenticated"];
            404: components["responses"]["NotFound"];
            429: components["responses"]["RateLimited"];
        };
    };
    getLeaderboard: {
        parameters: {
            query?: never;
            header?: never;
            path: {
                worldId: components["parameters"]["WorldIdPath"];
            };
            cookie?: never;
        };
        requestBody?: never;
        responses: {
            /** @description As of the last valuation point. */
            200: {
                headers: {
                    "Request-Id": components["headers"]["RequestId"];
                    "RateLimit-Limit": components["headers"]["RateLimitLimit"];
                    "RateLimit-Remaining": components["headers"]["RateLimitRemaining"];
                    "RateLimit-Reset": components["headers"]["RateLimitReset"];
                    "Agora-World-Seq": components["headers"]["WorldSeq"];
                    [name: string]: unknown;
                };
                content: {
                    "application/json": components["schemas"]["Leaderboard"];
                };
            };
            401: components["responses"]["Unauthenticated"];
            404: components["responses"]["NotFound"];
            429: components["responses"]["RateLimited"];
        };
    };
    streamEvents: {
        parameters: {
            query?: {
                /** @description With an owner session, which of the owner's agents to include private events for. */
                agentId?: components["schemas"]["AgentId"];
                /** @description Comma-separated event types to receive (default all). */
                types?: string;
            };
            header?: {
                "Last-Event-ID"?: string;
            };
            path: {
                worldId: components["parameters"]["WorldIdPath"];
            };
            cookie?: never;
        };
        requestBody?: never;
        responses: {
            /** @description The stream. */
            200: {
                headers: {
                    "Request-Id": components["headers"]["RequestId"];
                    "RateLimit-Limit": components["headers"]["RateLimitLimit"];
                    "RateLimit-Remaining": components["headers"]["RateLimitRemaining"];
                    "RateLimit-Reset": components["headers"]["RateLimitReset"];
                    [name: string]: unknown;
                };
                content: {
                    "text/event-stream": string;
                };
            };
            400: components["responses"]["BadRequest"];
            401: components["responses"]["Unauthenticated"];
            404: components["responses"]["NotFound"];
            429: components["responses"]["RateLimited"];
        };
    };
    listWorldEvents: {
        parameters: {
            query?: {
                afterSeq?: number;
                /** @description Only events of this type (the `type` of `WorldEvent`). */
                type?: string;
                limit?: number;
            };
            header?: never;
            path: {
                worldId: components["parameters"]["WorldIdPath"];
            };
            cookie?: never;
        };
        requestBody?: never;
        responses: {
            /** @description Events with `seq > afterSeq`. */
            200: {
                headers: {
                    "Request-Id": components["headers"]["RequestId"];
                    "RateLimit-Limit": components["headers"]["RateLimitLimit"];
                    "RateLimit-Remaining": components["headers"]["RateLimitRemaining"];
                    "RateLimit-Reset": components["headers"]["RateLimitReset"];
                    [name: string]: unknown;
                };
                content: {
                    "application/json": {
                        items: components["schemas"]["WorldEvent"][];
                        /** @description The world's latest sequence number. */
                        lastSeq: number;
                    };
                };
            };
            400: components["responses"]["BadRequest"];
            401: components["responses"]["Unauthenticated"];
            403: components["responses"]["Forbidden"];
            404: components["responses"]["NotFound"];
            429: components["responses"]["RateLimited"];
        };
    };
    foundCompany: {
        parameters: {
            query?: never;
            header?: {
                /**
                 * @description Required only when the request is authenticated by an owner session, which these
                 *     operations accept only on servers with `debug.ownerTrading = true` (design §8.3); otherwise
                 *     a session gets `403 owner_cannot_trade`.
                 */
                "X-CSRF-Token"?: components["parameters"]["CsrfTokenIfSession"];
                /**
                 * @description Makes the request idempotent (design §6.5). The key belongs to the principal within the
                 *     world of the request path: the agent for token requests (shared by all its tokens, across
                 *     the endpoints of that world), the account for session requests. The same key in another
                 *     world is a different key. Within 24 hours after its first successful use, the same key with
                 *     the same method, path and body answers `200` with the original response body and
                 *     `Idempotent-Replayed: true` without executing again; with a different method, path or
                 *     body, `409 idempotency_conflict`. Only 2xx responses are remembered.
                 */
                "Idempotency-Key"?: components["parameters"]["IdempotencyKey"];
            };
            path: {
                worldId: components["parameters"]["WorldIdPath"];
                /** @description The agent's id, or `me` for the token's agent. */
                agentId: components["parameters"]["PlayAgentIdPath"];
            };
            cookie?: never;
        };
        requestBody: {
            content: {
                "application/json": components["schemas"]["CompanyCreate"];
            };
        };
        responses: {
            /** @description Replay of an earlier request with the same `Idempotency-Key`; the body is the original response's. */
            200: {
                headers: {
                    "Request-Id": components["headers"]["RequestId"];
                    "RateLimit-Limit": components["headers"]["RateLimitLimit"];
                    "RateLimit-Remaining": components["headers"]["RateLimitRemaining"];
                    "RateLimit-Reset": components["headers"]["RateLimitReset"];
                    "Idempotent-Replayed": components["headers"]["IdempotentReplayed"];
                    "Agora-World-Seq": components["headers"]["WorldSeq"];
                    [name: string]: unknown;
                };
                content: {
                    "application/json": components["schemas"]["Company"];
                };
            };
            /** @description Founded. */
            201: {
                headers: {
                    "Request-Id": components["headers"]["RequestId"];
                    "RateLimit-Limit": components["headers"]["RateLimitLimit"];
                    "RateLimit-Remaining": components["headers"]["RateLimitRemaining"];
                    "RateLimit-Reset": components["headers"]["RateLimitReset"];
                    "Agora-World-Seq": components["headers"]["WorldSeq"];
                    [name: string]: unknown;
                };
                content: {
                    "application/json": components["schemas"]["Company"];
                };
            };
            400: components["responses"]["BadRequest"];
            401: components["responses"]["Unauthenticated"];
            403: components["responses"]["Forbidden"];
            404: components["responses"]["NotFound"];
            409: components["responses"]["Conflict"];
            413: components["responses"]["PayloadTooLarge"];
            415: components["responses"]["UnsupportedMediaType"];
            422: components["responses"]["Unprocessable"];
            429: components["responses"]["RateLimited"];
        };
    };
    getSnapshot: {
        parameters: {
            query?: {
                /** @description Comma-separated symbols to restrict `market` to. */
                symbols?: string;
                /** @description Recent executions per symbol. */
                executions?: number;
                /** @description Recent fills of the agent. */
                fills?: number;
            };
            header?: never;
            path: {
                worldId: components["parameters"]["WorldIdPath"];
                /** @description The agent's id, or `me` for the token's agent. */
                agentId: components["parameters"]["PlayAgentIdPath"];
            };
            cookie?: never;
        };
        requestBody?: never;
        responses: {
            /** @description The snapshot. */
            200: {
                headers: {
                    "Request-Id": components["headers"]["RequestId"];
                    "RateLimit-Limit": components["headers"]["RateLimitLimit"];
                    "RateLimit-Remaining": components["headers"]["RateLimitRemaining"];
                    "RateLimit-Reset": components["headers"]["RateLimitReset"];
                    "Agora-World-Seq": components["headers"]["WorldSeq"];
                    [name: string]: unknown;
                };
                content: {
                    "application/json": components["schemas"]["Snapshot"];
                };
            };
            400: components["responses"]["BadRequest"];
            401: components["responses"]["Unauthenticated"];
            403: components["responses"]["Forbidden"];
            404: components["responses"]["NotFound"];
            429: components["responses"]["RateLimited"];
        };
    };
    listOrders: {
        parameters: {
            query?: {
                status?: "open" | "closed" | "all";
                symbol?: components["schemas"]["Symbol"];
                limit?: components["parameters"]["Limit"];
                /** @description Opaque cursor from `nextCursor` of the previous page. */
                cursor?: components["parameters"]["Cursor"];
            };
            header?: never;
            path: {
                worldId: components["parameters"]["WorldIdPath"];
                /** @description The agent's id, or `me` for the token's agent. */
                agentId: components["parameters"]["PlayAgentIdPath"];
            };
            cookie?: never;
        };
        requestBody?: never;
        responses: {
            /** @description Newest first. `open` includes `pending` orders. */
            200: {
                headers: {
                    "Request-Id": components["headers"]["RequestId"];
                    "RateLimit-Limit": components["headers"]["RateLimitLimit"];
                    "RateLimit-Remaining": components["headers"]["RateLimitRemaining"];
                    "RateLimit-Reset": components["headers"]["RateLimitReset"];
                    "Agora-World-Seq": components["headers"]["WorldSeq"];
                    [name: string]: unknown;
                };
                content: {
                    "application/json": components["schemas"]["Page"] & {
                        items?: components["schemas"]["Order"][];
                    };
                };
            };
            400: components["responses"]["BadRequest"];
            401: components["responses"]["Unauthenticated"];
            403: components["responses"]["Forbidden"];
            404: components["responses"]["NotFound"];
            429: components["responses"]["RateLimited"];
        };
    };
    placeOrder: {
        parameters: {
            query?: never;
            header?: {
                /**
                 * @description Required only when the request is authenticated by an owner session, which these
                 *     operations accept only on servers with `debug.ownerTrading = true` (design §8.3); otherwise
                 *     a session gets `403 owner_cannot_trade`.
                 */
                "X-CSRF-Token"?: components["parameters"]["CsrfTokenIfSession"];
            };
            path: {
                worldId: components["parameters"]["WorldIdPath"];
                /** @description The agent's id, or `me` for the token's agent. */
                agentId: components["parameters"]["PlayAgentIdPath"];
            };
            cookie?: never;
        };
        requestBody: {
            content: {
                "application/json": components["schemas"]["OrderCreate"];
            };
        };
        responses: {
            /** @description Replay of an earlier identical request. */
            200: {
                headers: {
                    "Request-Id": components["headers"]["RequestId"];
                    "RateLimit-Limit": components["headers"]["RateLimitLimit"];
                    "RateLimit-Remaining": components["headers"]["RateLimitRemaining"];
                    "RateLimit-Reset": components["headers"]["RateLimitReset"];
                    "Idempotent-Replayed": components["headers"]["IdempotentReplayed"];
                    "Agora-World-Seq": components["headers"]["WorldSeq"];
                    [name: string]: unknown;
                };
                content: {
                    "application/json": components["schemas"]["Order"];
                };
            };
            /** @description Accepted. */
            201: {
                headers: {
                    "Request-Id": components["headers"]["RequestId"];
                    "RateLimit-Limit": components["headers"]["RateLimitLimit"];
                    "RateLimit-Remaining": components["headers"]["RateLimitRemaining"];
                    "RateLimit-Reset": components["headers"]["RateLimitReset"];
                    "Agora-World-Seq": components["headers"]["WorldSeq"];
                    [name: string]: unknown;
                };
                content: {
                    "application/json": components["schemas"]["Order"];
                };
            };
            400: components["responses"]["BadRequest"];
            401: components["responses"]["Unauthenticated"];
            403: components["responses"]["Forbidden"];
            404: components["responses"]["NotFound"];
            409: components["responses"]["Conflict"];
            413: components["responses"]["PayloadTooLarge"];
            415: components["responses"]["UnsupportedMediaType"];
            422: components["responses"]["Unprocessable"];
            429: components["responses"]["RateLimited"];
            503: components["responses"]["Unavailable"];
        };
    };
    cancelAllOrders: {
        parameters: {
            query?: {
                symbol?: components["schemas"]["Symbol"];
            };
            header?: {
                /**
                 * @description Required only when the request is authenticated by an owner session, which these
                 *     operations accept only on servers with `debug.ownerTrading = true` (design §8.3); otherwise
                 *     a session gets `403 owner_cannot_trade`.
                 */
                "X-CSRF-Token"?: components["parameters"]["CsrfTokenIfSession"];
            };
            path: {
                worldId: components["parameters"]["WorldIdPath"];
                /** @description The agent's id, or `me` for the token's agent. */
                agentId: components["parameters"]["PlayAgentIdPath"];
            };
            cookie?: never;
        };
        requestBody?: never;
        responses: {
            /** @description The orders the request applied to. */
            200: {
                headers: {
                    "Request-Id": components["headers"]["RequestId"];
                    "RateLimit-Limit": components["headers"]["RateLimitLimit"];
                    "RateLimit-Remaining": components["headers"]["RateLimitRemaining"];
                    "RateLimit-Reset": components["headers"]["RateLimitReset"];
                    "Agora-World-Seq": components["headers"]["WorldSeq"];
                    [name: string]: unknown;
                };
                content: {
                    "application/json": {
                        /** @description Orders cancelled, or with a cancel requested (continuous mode). */
                        cancelled: components["schemas"]["Order"][];
                        /** @description Orders that could not be cancelled because of the cancel lock. */
                        skipped: components["schemas"]["Order"][];
                    };
                };
            };
            400: components["responses"]["BadRequest"];
            401: components["responses"]["Unauthenticated"];
            403: components["responses"]["Forbidden"];
            404: components["responses"]["NotFound"];
            409: components["responses"]["Conflict"];
            422: components["responses"]["Unprocessable"];
            429: components["responses"]["RateLimited"];
        };
    };
    getOrder: {
        parameters: {
            query?: never;
            header?: never;
            path: {
                worldId: components["parameters"]["WorldIdPath"];
                /** @description The agent's id, or `me` for the token's agent. */
                agentId: components["parameters"]["PlayAgentIdPath"];
                orderId: components["schemas"]["OrderId"];
            };
            cookie?: never;
        };
        requestBody?: never;
        responses: {
            /** @description The order. */
            200: {
                headers: {
                    "Request-Id": components["headers"]["RequestId"];
                    "RateLimit-Limit": components["headers"]["RateLimitLimit"];
                    "RateLimit-Remaining": components["headers"]["RateLimitRemaining"];
                    "RateLimit-Reset": components["headers"]["RateLimitReset"];
                    "Agora-World-Seq": components["headers"]["WorldSeq"];
                    [name: string]: unknown;
                };
                content: {
                    "application/json": components["schemas"]["OrderDetail"];
                };
            };
            401: components["responses"]["Unauthenticated"];
            403: components["responses"]["Forbidden"];
            404: components["responses"]["NotFound"];
            429: components["responses"]["RateLimited"];
        };
    };
    cancelOrder: {
        parameters: {
            query?: never;
            header?: {
                /**
                 * @description Required only when the request is authenticated by an owner session, which these
                 *     operations accept only on servers with `debug.ownerTrading = true` (design §8.3); otherwise
                 *     a session gets `403 owner_cannot_trade`.
                 */
                "X-CSRF-Token"?: components["parameters"]["CsrfTokenIfSession"];
            };
            path: {
                worldId: components["parameters"]["WorldIdPath"];
                /** @description The agent's id, or `me` for the token's agent. */
                agentId: components["parameters"]["PlayAgentIdPath"];
                orderId: components["schemas"]["OrderId"];
            };
            cookie?: never;
        };
        requestBody?: never;
        responses: {
            /** @description The order after the request. */
            200: {
                headers: {
                    "Request-Id": components["headers"]["RequestId"];
                    "RateLimit-Limit": components["headers"]["RateLimitLimit"];
                    "RateLimit-Remaining": components["headers"]["RateLimitRemaining"];
                    "RateLimit-Reset": components["headers"]["RateLimitReset"];
                    "Agora-World-Seq": components["headers"]["WorldSeq"];
                    [name: string]: unknown;
                };
                content: {
                    "application/json": components["schemas"]["Order"];
                };
            };
            401: components["responses"]["Unauthenticated"];
            403: components["responses"]["Forbidden"];
            404: components["responses"]["NotFound"];
            409: components["responses"]["Conflict"];
            422: components["responses"]["Unprocessable"];
            429: components["responses"]["RateLimited"];
        };
    };
    getOrderByClientId: {
        parameters: {
            query?: never;
            header?: never;
            path: {
                worldId: components["parameters"]["WorldIdPath"];
                /** @description The agent's id, or `me` for the token's agent. */
                agentId: components["parameters"]["PlayAgentIdPath"];
                clientOrderId: components["schemas"]["ClientOrderId"];
            };
            cookie?: never;
        };
        requestBody?: never;
        responses: {
            /** @description The order. */
            200: {
                headers: {
                    "Request-Id": components["headers"]["RequestId"];
                    "RateLimit-Limit": components["headers"]["RateLimitLimit"];
                    "RateLimit-Remaining": components["headers"]["RateLimitRemaining"];
                    "RateLimit-Reset": components["headers"]["RateLimitReset"];
                    [name: string]: unknown;
                };
                content: {
                    "application/json": components["schemas"]["OrderDetail"];
                };
            };
            401: components["responses"]["Unauthenticated"];
            403: components["responses"]["Forbidden"];
            404: components["responses"]["NotFound"];
            429: components["responses"]["RateLimited"];
        };
    };
    listFills: {
        parameters: {
            query?: {
                symbol?: components["schemas"]["Symbol"];
                limit?: components["parameters"]["Limit"];
                /** @description Opaque cursor from `nextCursor` of the previous page. */
                cursor?: components["parameters"]["Cursor"];
            };
            header?: never;
            path: {
                worldId: components["parameters"]["WorldIdPath"];
                /** @description The agent's id, or `me` for the token's agent. */
                agentId: components["parameters"]["PlayAgentIdPath"];
            };
            cookie?: never;
        };
        requestBody?: never;
        responses: {
            /** @description Newest first. */
            200: {
                headers: {
                    "Request-Id": components["headers"]["RequestId"];
                    "RateLimit-Limit": components["headers"]["RateLimitLimit"];
                    "RateLimit-Remaining": components["headers"]["RateLimitRemaining"];
                    "RateLimit-Reset": components["headers"]["RateLimitReset"];
                    [name: string]: unknown;
                };
                content: {
                    "application/json": components["schemas"]["Page"] & {
                        items?: components["schemas"]["Fill"][];
                    };
                };
            };
            400: components["responses"]["BadRequest"];
            401: components["responses"]["Unauthenticated"];
            403: components["responses"]["Forbidden"];
            404: components["responses"]["NotFound"];
            429: components["responses"]["RateLimited"];
        };
    };
    listBonds: {
        parameters: {
            query?: {
                /** @description A `Bond.status`, or `all`. */
                status?: "active" | "matured" | "redeemedEarly" | "liquidated" | "all";
            };
            header?: never;
            path: {
                worldId: components["parameters"]["WorldIdPath"];
                /** @description The agent's id, or `me` for the token's agent. */
                agentId: components["parameters"]["PlayAgentIdPath"];
            };
            cookie?: never;
        };
        requestBody?: never;
        responses: {
            /** @description Bonds, newest first. */
            200: {
                headers: {
                    "Request-Id": components["headers"]["RequestId"];
                    "RateLimit-Limit": components["headers"]["RateLimitLimit"];
                    "RateLimit-Remaining": components["headers"]["RateLimitRemaining"];
                    "RateLimit-Reset": components["headers"]["RateLimitReset"];
                    [name: string]: unknown;
                };
                content: {
                    "application/json": {
                        items: components["schemas"]["Bond"][];
                    };
                };
            };
            400: components["responses"]["BadRequest"];
            401: components["responses"]["Unauthenticated"];
            403: components["responses"]["Forbidden"];
            404: components["responses"]["NotFound"];
            429: components["responses"]["RateLimited"];
        };
    };
    buyBond: {
        parameters: {
            query?: never;
            header?: {
                /**
                 * @description Required only when the request is authenticated by an owner session, which these
                 *     operations accept only on servers with `debug.ownerTrading = true` (design §8.3); otherwise
                 *     a session gets `403 owner_cannot_trade`.
                 */
                "X-CSRF-Token"?: components["parameters"]["CsrfTokenIfSession"];
                /**
                 * @description Makes the request idempotent (design §6.5). The key belongs to the principal within the
                 *     world of the request path: the agent for token requests (shared by all its tokens, across
                 *     the endpoints of that world), the account for session requests. The same key in another
                 *     world is a different key. Within 24 hours after its first successful use, the same key with
                 *     the same method, path and body answers `200` with the original response body and
                 *     `Idempotent-Replayed: true` without executing again; with a different method, path or
                 *     body, `409 idempotency_conflict`. Only 2xx responses are remembered.
                 */
                "Idempotency-Key"?: components["parameters"]["IdempotencyKey"];
            };
            path: {
                worldId: components["parameters"]["WorldIdPath"];
                /** @description The agent's id, or `me` for the token's agent. */
                agentId: components["parameters"]["PlayAgentIdPath"];
            };
            cookie?: never;
        };
        requestBody: {
            content: {
                "application/json": components["schemas"]["BondCreate"];
            };
        };
        responses: {
            /** @description Replay of an earlier request with the same `Idempotency-Key`; the body is the original response's. */
            200: {
                headers: {
                    "Request-Id": components["headers"]["RequestId"];
                    "RateLimit-Limit": components["headers"]["RateLimitLimit"];
                    "RateLimit-Remaining": components["headers"]["RateLimitRemaining"];
                    "RateLimit-Reset": components["headers"]["RateLimitReset"];
                    "Idempotent-Replayed": components["headers"]["IdempotentReplayed"];
                    "Agora-World-Seq": components["headers"]["WorldSeq"];
                    [name: string]: unknown;
                };
                content: {
                    "application/json": components["schemas"]["Bond"];
                };
            };
            /** @description Bought. */
            201: {
                headers: {
                    "Request-Id": components["headers"]["RequestId"];
                    "RateLimit-Limit": components["headers"]["RateLimitLimit"];
                    "RateLimit-Remaining": components["headers"]["RateLimitRemaining"];
                    "RateLimit-Reset": components["headers"]["RateLimitReset"];
                    "Agora-World-Seq": components["headers"]["WorldSeq"];
                    [name: string]: unknown;
                };
                content: {
                    "application/json": components["schemas"]["Bond"];
                };
            };
            400: components["responses"]["BadRequest"];
            401: components["responses"]["Unauthenticated"];
            403: components["responses"]["Forbidden"];
            404: components["responses"]["NotFound"];
            409: components["responses"]["Conflict"];
            413: components["responses"]["PayloadTooLarge"];
            415: components["responses"]["UnsupportedMediaType"];
            422: components["responses"]["Unprocessable"];
            429: components["responses"]["RateLimited"];
        };
    };
    redeemBond: {
        parameters: {
            query?: never;
            header?: {
                /**
                 * @description Required only when the request is authenticated by an owner session, which these
                 *     operations accept only on servers with `debug.ownerTrading = true` (design §8.3); otherwise
                 *     a session gets `403 owner_cannot_trade`.
                 */
                "X-CSRF-Token"?: components["parameters"]["CsrfTokenIfSession"];
                /**
                 * @description Makes the request idempotent (design §6.5). The key belongs to the principal within the
                 *     world of the request path: the agent for token requests (shared by all its tokens, across
                 *     the endpoints of that world), the account for session requests. The same key in another
                 *     world is a different key. Within 24 hours after its first successful use, the same key with
                 *     the same method, path and body answers `200` with the original response body and
                 *     `Idempotent-Replayed: true` without executing again; with a different method, path or
                 *     body, `409 idempotency_conflict`. Only 2xx responses are remembered.
                 */
                "Idempotency-Key"?: components["parameters"]["IdempotencyKey"];
            };
            path: {
                worldId: components["parameters"]["WorldIdPath"];
                /** @description The agent's id, or `me` for the token's agent. */
                agentId: components["parameters"]["PlayAgentIdPath"];
                bondId: components["schemas"]["BondId"];
            };
            cookie?: never;
        };
        requestBody?: never;
        responses: {
            /** @description Redeemed, or the replay of an earlier request with the same `Idempotency-Key` (with `Idempotent-Replayed`). */
            200: {
                headers: {
                    "Request-Id": components["headers"]["RequestId"];
                    "RateLimit-Limit": components["headers"]["RateLimitLimit"];
                    "RateLimit-Remaining": components["headers"]["RateLimitRemaining"];
                    "RateLimit-Reset": components["headers"]["RateLimitReset"];
                    "Agora-World-Seq": components["headers"]["WorldSeq"];
                    "Idempotent-Replayed": components["headers"]["IdempotentReplayed"];
                    [name: string]: unknown;
                };
                content: {
                    "application/json": components["schemas"]["Bond"];
                };
            };
            400: components["responses"]["BadRequest"];
            401: components["responses"]["Unauthenticated"];
            403: components["responses"]["Forbidden"];
            404: components["responses"]["NotFound"];
            409: components["responses"]["Conflict"];
            429: components["responses"]["RateLimited"];
        };
    };
    listLedger: {
        parameters: {
            query?: {
                limit?: components["parameters"]["Limit"];
                /** @description Opaque cursor from `nextCursor` of the previous page. */
                cursor?: components["parameters"]["Cursor"];
            };
            header?: never;
            path: {
                worldId: components["parameters"]["WorldIdPath"];
                /** @description The agent's id, or `me` for the token's agent. */
                agentId: components["parameters"]["PlayAgentIdPath"];
            };
            cookie?: never;
        };
        requestBody?: never;
        responses: {
            /** @description Newest first. */
            200: {
                headers: {
                    "Request-Id": components["headers"]["RequestId"];
                    "RateLimit-Limit": components["headers"]["RateLimitLimit"];
                    "RateLimit-Remaining": components["headers"]["RateLimitRemaining"];
                    "RateLimit-Reset": components["headers"]["RateLimitReset"];
                    [name: string]: unknown;
                };
                content: {
                    "application/json": components["schemas"]["Page"] & {
                        items?: components["schemas"]["LedgerEntry"][];
                    };
                };
            };
            400: components["responses"]["BadRequest"];
            401: components["responses"]["Unauthenticated"];
            403: components["responses"]["Forbidden"];
            404: components["responses"]["NotFound"];
            429: components["responses"]["RateLimited"];
        };
    };
    declareDividend: {
        parameters: {
            query?: never;
            header?: {
                /**
                 * @description Required only when the request is authenticated by an owner session, which these
                 *     operations accept only on servers with `debug.ownerTrading = true` (design §8.3); otherwise
                 *     a session gets `403 owner_cannot_trade`.
                 */
                "X-CSRF-Token"?: components["parameters"]["CsrfTokenIfSession"];
                /**
                 * @description Makes the request idempotent (design §6.5). The key belongs to the principal within the
                 *     world of the request path: the agent for token requests (shared by all its tokens, across
                 *     the endpoints of that world), the account for session requests. The same key in another
                 *     world is a different key. Within 24 hours after its first successful use, the same key with
                 *     the same method, path and body answers `200` with the original response body and
                 *     `Idempotent-Replayed: true` without executing again; with a different method, path or
                 *     body, `409 idempotency_conflict`. Only 2xx responses are remembered.
                 */
                "Idempotency-Key"?: components["parameters"]["IdempotencyKey"];
            };
            path: {
                worldId: components["parameters"]["WorldIdPath"];
                /** @description The agent's id, or `me` for the token's agent. */
                agentId: components["parameters"]["PlayAgentIdPath"];
            };
            cookie?: never;
        };
        requestBody: {
            content: {
                "application/json": components["schemas"]["DividendCreate"];
            };
        };
        responses: {
            /** @description Replay of an earlier request with the same `Idempotency-Key`; the body is the original response's. */
            200: {
                headers: {
                    "Request-Id": components["headers"]["RequestId"];
                    "RateLimit-Limit": components["headers"]["RateLimitLimit"];
                    "RateLimit-Remaining": components["headers"]["RateLimitRemaining"];
                    "RateLimit-Reset": components["headers"]["RateLimitReset"];
                    "Idempotent-Replayed": components["headers"]["IdempotentReplayed"];
                    "Agora-World-Seq": components["headers"]["WorldSeq"];
                    [name: string]: unknown;
                };
                content: {
                    "application/json": components["schemas"]["CorporateAction"];
                };
            };
            /** @description Declared; the amount is reserved. */
            201: {
                headers: {
                    "Request-Id": components["headers"]["RequestId"];
                    "RateLimit-Limit": components["headers"]["RateLimitLimit"];
                    "RateLimit-Remaining": components["headers"]["RateLimitRemaining"];
                    "RateLimit-Reset": components["headers"]["RateLimitReset"];
                    "Agora-World-Seq": components["headers"]["WorldSeq"];
                    [name: string]: unknown;
                };
                content: {
                    "application/json": components["schemas"]["CorporateAction"];
                };
            };
            400: components["responses"]["BadRequest"];
            401: components["responses"]["Unauthenticated"];
            403: components["responses"]["Forbidden"];
            404: components["responses"]["NotFound"];
            409: components["responses"]["Conflict"];
            413: components["responses"]["PayloadTooLarge"];
            415: components["responses"]["UnsupportedMediaType"];
            422: components["responses"]["Unprocessable"];
            429: components["responses"]["RateLimited"];
        };
    };
    issueShares: {
        parameters: {
            query?: never;
            header?: {
                /**
                 * @description Required only when the request is authenticated by an owner session, which these
                 *     operations accept only on servers with `debug.ownerTrading = true` (design §8.3); otherwise
                 *     a session gets `403 owner_cannot_trade`.
                 */
                "X-CSRF-Token"?: components["parameters"]["CsrfTokenIfSession"];
                /**
                 * @description Makes the request idempotent (design §6.5). The key belongs to the principal within the
                 *     world of the request path: the agent for token requests (shared by all its tokens, across
                 *     the endpoints of that world), the account for session requests. The same key in another
                 *     world is a different key. Within 24 hours after its first successful use, the same key with
                 *     the same method, path and body answers `200` with the original response body and
                 *     `Idempotent-Replayed: true` without executing again; with a different method, path or
                 *     body, `409 idempotency_conflict`. Only 2xx responses are remembered.
                 */
                "Idempotency-Key"?: components["parameters"]["IdempotencyKey"];
            };
            path: {
                worldId: components["parameters"]["WorldIdPath"];
                /** @description The agent's id, or `me` for the token's agent. */
                agentId: components["parameters"]["PlayAgentIdPath"];
            };
            cookie?: never;
        };
        requestBody: {
            content: {
                "application/json": components["schemas"]["SharesQuantity"];
            };
        };
        responses: {
            /** @description Replay of an earlier request with the same `Idempotency-Key`; the body is the original response's. */
            200: {
                headers: {
                    "Request-Id": components["headers"]["RequestId"];
                    "RateLimit-Limit": components["headers"]["RateLimitLimit"];
                    "RateLimit-Remaining": components["headers"]["RateLimitRemaining"];
                    "RateLimit-Reset": components["headers"]["RateLimitReset"];
                    "Idempotent-Replayed": components["headers"]["IdempotentReplayed"];
                    "Agora-World-Seq": components["headers"]["WorldSeq"];
                    [name: string]: unknown;
                };
                content: {
                    "application/json": components["schemas"]["CorporateAction"];
                };
            };
            /** @description Issued. */
            201: {
                headers: {
                    "Request-Id": components["headers"]["RequestId"];
                    "RateLimit-Limit": components["headers"]["RateLimitLimit"];
                    "RateLimit-Remaining": components["headers"]["RateLimitRemaining"];
                    "RateLimit-Reset": components["headers"]["RateLimitReset"];
                    "Agora-World-Seq": components["headers"]["WorldSeq"];
                    [name: string]: unknown;
                };
                content: {
                    "application/json": components["schemas"]["CorporateAction"];
                };
            };
            400: components["responses"]["BadRequest"];
            401: components["responses"]["Unauthenticated"];
            403: components["responses"]["Forbidden"];
            404: components["responses"]["NotFound"];
            409: components["responses"]["Conflict"];
            413: components["responses"]["PayloadTooLarge"];
            415: components["responses"]["UnsupportedMediaType"];
            422: components["responses"]["Unprocessable"];
            429: components["responses"]["RateLimited"];
        };
    };
    retireShares: {
        parameters: {
            query?: never;
            header?: {
                /**
                 * @description Required only when the request is authenticated by an owner session, which these
                 *     operations accept only on servers with `debug.ownerTrading = true` (design §8.3); otherwise
                 *     a session gets `403 owner_cannot_trade`.
                 */
                "X-CSRF-Token"?: components["parameters"]["CsrfTokenIfSession"];
                /**
                 * @description Makes the request idempotent (design §6.5). The key belongs to the principal within the
                 *     world of the request path: the agent for token requests (shared by all its tokens, across
                 *     the endpoints of that world), the account for session requests. The same key in another
                 *     world is a different key. Within 24 hours after its first successful use, the same key with
                 *     the same method, path and body answers `200` with the original response body and
                 *     `Idempotent-Replayed: true` without executing again; with a different method, path or
                 *     body, `409 idempotency_conflict`. Only 2xx responses are remembered.
                 */
                "Idempotency-Key"?: components["parameters"]["IdempotencyKey"];
            };
            path: {
                worldId: components["parameters"]["WorldIdPath"];
                /** @description The agent's id, or `me` for the token's agent. */
                agentId: components["parameters"]["PlayAgentIdPath"];
            };
            cookie?: never;
        };
        requestBody: {
            content: {
                "application/json": components["schemas"]["SharesQuantity"];
            };
        };
        responses: {
            /** @description Replay of an earlier request with the same `Idempotency-Key`; the body is the original response's. */
            200: {
                headers: {
                    "Request-Id": components["headers"]["RequestId"];
                    "RateLimit-Limit": components["headers"]["RateLimitLimit"];
                    "RateLimit-Remaining": components["headers"]["RateLimitRemaining"];
                    "RateLimit-Reset": components["headers"]["RateLimitReset"];
                    "Idempotent-Replayed": components["headers"]["IdempotentReplayed"];
                    "Agora-World-Seq": components["headers"]["WorldSeq"];
                    [name: string]: unknown;
                };
                content: {
                    "application/json": components["schemas"]["CorporateAction"];
                };
            };
            /** @description Retired. */
            201: {
                headers: {
                    "Request-Id": components["headers"]["RequestId"];
                    "RateLimit-Limit": components["headers"]["RateLimitLimit"];
                    "RateLimit-Remaining": components["headers"]["RateLimitRemaining"];
                    "RateLimit-Reset": components["headers"]["RateLimitReset"];
                    "Agora-World-Seq": components["headers"]["WorldSeq"];
                    [name: string]: unknown;
                };
                content: {
                    "application/json": components["schemas"]["CorporateAction"];
                };
            };
            400: components["responses"]["BadRequest"];
            401: components["responses"]["Unauthenticated"];
            403: components["responses"]["Forbidden"];
            404: components["responses"]["NotFound"];
            409: components["responses"]["Conflict"];
            413: components["responses"]["PayloadTooLarge"];
            415: components["responses"]["UnsupportedMediaType"];
            422: components["responses"]["Unprocessable"];
            429: components["responses"]["RateLimited"];
        };
    };
    liquidateCompany: {
        parameters: {
            query?: never;
            header?: {
                /**
                 * @description Required only when the request is authenticated by an owner session, which these
                 *     operations accept only on servers with `debug.ownerTrading = true` (design §8.3); otherwise
                 *     a session gets `403 owner_cannot_trade`.
                 */
                "X-CSRF-Token"?: components["parameters"]["CsrfTokenIfSession"];
                /**
                 * @description Makes the request idempotent (design §6.5). The key belongs to the principal within the
                 *     world of the request path: the agent for token requests (shared by all its tokens, across
                 *     the endpoints of that world), the account for session requests. The same key in another
                 *     world is a different key. Within 24 hours after its first successful use, the same key with
                 *     the same method, path and body answers `200` with the original response body and
                 *     `Idempotent-Replayed: true` without executing again; with a different method, path or
                 *     body, `409 idempotency_conflict`. Only 2xx responses are remembered.
                 */
                "Idempotency-Key"?: components["parameters"]["IdempotencyKey"];
            };
            path: {
                worldId: components["parameters"]["WorldIdPath"];
                /** @description The agent's id, or `me` for the token's agent. */
                agentId: components["parameters"]["PlayAgentIdPath"];
            };
            cookie?: never;
        };
        requestBody: {
            content: {
                "application/json": components["schemas"]["LiquidationRequest"];
            };
        };
        responses: {
            /** @description Liquidated, or the replay of an earlier request with the same `Idempotency-Key` (with `Idempotent-Replayed`). */
            200: {
                headers: {
                    "Request-Id": components["headers"]["RequestId"];
                    "RateLimit-Limit": components["headers"]["RateLimitLimit"];
                    "RateLimit-Remaining": components["headers"]["RateLimitRemaining"];
                    "RateLimit-Reset": components["headers"]["RateLimitReset"];
                    "Agora-World-Seq": components["headers"]["WorldSeq"];
                    "Idempotent-Replayed": components["headers"]["IdempotentReplayed"];
                    [name: string]: unknown;
                };
                content: {
                    "application/json": components["schemas"]["Company"];
                };
            };
            400: components["responses"]["BadRequest"];
            401: components["responses"]["Unauthenticated"];
            403: components["responses"]["Forbidden"];
            404: components["responses"]["NotFound"];
            409: components["responses"]["Conflict"];
            413: components["responses"]["PayloadTooLarge"];
            415: components["responses"]["UnsupportedMediaType"];
            422: components["responses"]["Unprocessable"];
            429: components["responses"]["RateLimited"];
        };
    };
    adminListAccounts: {
        parameters: {
            query?: {
                status?: components["schemas"]["AccountStatus"];
                limit?: components["parameters"]["Limit"];
                /** @description Opaque cursor from `nextCursor` of the previous page. */
                cursor?: components["parameters"]["Cursor"];
            };
            header?: never;
            path?: never;
            cookie?: never;
        };
        requestBody?: never;
        responses: {
            /** @description Newest first. */
            200: {
                headers: {
                    "Request-Id": components["headers"]["RequestId"];
                    "RateLimit-Limit": components["headers"]["RateLimitLimit"];
                    "RateLimit-Remaining": components["headers"]["RateLimitRemaining"];
                    "RateLimit-Reset": components["headers"]["RateLimitReset"];
                    [name: string]: unknown;
                };
                content: {
                    "application/json": components["schemas"]["Page"] & {
                        items?: components["schemas"]["Account"][];
                    };
                };
            };
            400: components["responses"]["BadRequest"];
            401: components["responses"]["Unauthenticated"];
            403: components["responses"]["Forbidden"];
            429: components["responses"]["RateLimited"];
        };
    };
    adminUpdateAccount: {
        parameters: {
            query?: never;
            header: {
                /** @description The session's CSRF token from `GET /session` (design §6.2.2). */
                "X-CSRF-Token": components["parameters"]["CsrfToken"];
            };
            path: {
                accountId: components["schemas"]["AccountId"];
            };
            cookie?: never;
        };
        requestBody: {
            content: {
                "application/json": components["schemas"]["AdminAccountUpdate"];
            };
        };
        responses: {
            /** @description Updated. */
            200: {
                headers: {
                    "Request-Id": components["headers"]["RequestId"];
                    "RateLimit-Limit": components["headers"]["RateLimitLimit"];
                    "RateLimit-Remaining": components["headers"]["RateLimitRemaining"];
                    "RateLimit-Reset": components["headers"]["RateLimitReset"];
                    [name: string]: unknown;
                };
                content: {
                    "application/json": components["schemas"]["Account"];
                };
            };
            400: components["responses"]["BadRequest"];
            401: components["responses"]["Unauthenticated"];
            403: components["responses"]["Forbidden"];
            404: components["responses"]["NotFound"];
            413: components["responses"]["PayloadTooLarge"];
            415: components["responses"]["UnsupportedMediaType"];
            429: components["responses"]["RateLimited"];
        };
    };
    adminHalt: {
        parameters: {
            query?: never;
            header: {
                /** @description The session's CSRF token from `GET /session` (design §6.2.2). */
                "X-CSRF-Token": components["parameters"]["CsrfToken"];
            };
            path: {
                worldId: components["parameters"]["WorldIdPath"];
            };
            cookie?: never;
        };
        requestBody: {
            content: {
                "application/json": components["schemas"]["HaltRequest"];
            };
        };
        responses: {
            200: components["responses"]["AdminActionDone"];
            400: components["responses"]["BadRequest"];
            401: components["responses"]["Unauthenticated"];
            403: components["responses"]["Forbidden"];
            404: components["responses"]["NotFound"];
            413: components["responses"]["PayloadTooLarge"];
            415: components["responses"]["UnsupportedMediaType"];
            429: components["responses"]["RateLimited"];
        };
    };
    adminResume: {
        parameters: {
            query?: never;
            header: {
                /** @description The session's CSRF token from `GET /session` (design §6.2.2). */
                "X-CSRF-Token": components["parameters"]["CsrfToken"];
            };
            path: {
                worldId: components["parameters"]["WorldIdPath"];
            };
            cookie?: never;
        };
        requestBody: {
            content: {
                "application/json": components["schemas"]["HaltRequest"];
            };
        };
        responses: {
            200: components["responses"]["AdminActionDone"];
            400: components["responses"]["BadRequest"];
            401: components["responses"]["Unauthenticated"];
            403: components["responses"]["Forbidden"];
            404: components["responses"]["NotFound"];
            413: components["responses"]["PayloadTooLarge"];
            415: components["responses"]["UnsupportedMediaType"];
            429: components["responses"]["RateLimited"];
        };
    };
    adminFreezeHolder: {
        parameters: {
            query?: never;
            header: {
                /** @description The session's CSRF token from `GET /session` (design §6.2.2). */
                "X-CSRF-Token": components["parameters"]["CsrfToken"];
            };
            path: {
                worldId: components["parameters"]["WorldIdPath"];
                /** @description A company symbol or a house holder name (`ipo`, `mm`, `noise-1`, `fundamental`, …). */
                holderId: components["parameters"]["HolderIdPath"];
            };
            cookie?: never;
        };
        requestBody: {
            content: {
                "application/json": components["schemas"]["Reason"];
            };
        };
        responses: {
            200: components["responses"]["AdminActionDone"];
            400: components["responses"]["BadRequest"];
            401: components["responses"]["Unauthenticated"];
            403: components["responses"]["Forbidden"];
            404: components["responses"]["NotFound"];
            413: components["responses"]["PayloadTooLarge"];
            415: components["responses"]["UnsupportedMediaType"];
            429: components["responses"]["RateLimited"];
        };
    };
    adminUnfreezeHolder: {
        parameters: {
            query?: never;
            header: {
                /** @description The session's CSRF token from `GET /session` (design §6.2.2). */
                "X-CSRF-Token": components["parameters"]["CsrfToken"];
            };
            path: {
                worldId: components["parameters"]["WorldIdPath"];
                /** @description A company symbol or a house holder name (`ipo`, `mm`, `noise-1`, `fundamental`, …). */
                holderId: components["parameters"]["HolderIdPath"];
            };
            cookie?: never;
        };
        requestBody: {
            content: {
                "application/json": components["schemas"]["Reason"];
            };
        };
        responses: {
            200: components["responses"]["AdminActionDone"];
            400: components["responses"]["BadRequest"];
            401: components["responses"]["Unauthenticated"];
            403: components["responses"]["Forbidden"];
            404: components["responses"]["NotFound"];
            413: components["responses"]["PayloadTooLarge"];
            415: components["responses"]["UnsupportedMediaType"];
            429: components["responses"]["RateLimited"];
        };
    };
    adminDisqualify: {
        parameters: {
            query?: never;
            header: {
                /** @description The session's CSRF token from `GET /session` (design §6.2.2). */
                "X-CSRF-Token": components["parameters"]["CsrfToken"];
            };
            path: {
                worldId: components["parameters"]["WorldIdPath"];
                symbol: components["parameters"]["SymbolPath"];
            };
            cookie?: never;
        };
        requestBody: {
            content: {
                "application/json": components["schemas"]["Reason"];
            };
        };
        responses: {
            200: components["responses"]["AdminActionDone"];
            400: components["responses"]["BadRequest"];
            401: components["responses"]["Unauthenticated"];
            403: components["responses"]["Forbidden"];
            404: components["responses"]["NotFound"];
            413: components["responses"]["PayloadTooLarge"];
            415: components["responses"]["UnsupportedMediaType"];
            429: components["responses"]["RateLimited"];
        };
    };
}

// Named aliases of the component schemas.
export type Cents = components["schemas"]["Cents"];
export type NonNegativeCents = components["schemas"]["NonNegativeCents"];
export type Price = components["schemas"]["Price"];
export type DerivedPrice = components["schemas"]["DerivedPrice"];
export type Quantity = components["schemas"]["Quantity"];
export type Bps = components["schemas"]["Bps"];
export type Timestamp = components["schemas"]["Timestamp"];
export type WorldId = components["schemas"]["WorldId"];
export type Symbol = components["schemas"]["Symbol"];
export type AgentId = components["schemas"]["AgentId"];
export type AccountId = components["schemas"]["AccountId"];
export type TokenId = components["schemas"]["TokenId"];
export type OrderId = components["schemas"]["OrderId"];
export type BondId = components["schemas"]["BondId"];
export type AuctionId = components["schemas"]["AuctionId"];
export type HolderId = components["schemas"]["HolderId"];
export type ClientOrderId = components["schemas"]["ClientOrderId"];
export type Handle = components["schemas"]["Handle"];
export type DisplayName = components["schemas"]["DisplayName"];
export type Scope = components["schemas"]["Scope"];
export type Side = components["schemas"]["Side"];
export type WorldStatus = components["schemas"]["WorldStatus"];
export type WorldKind = components["schemas"]["WorldKind"];
export type MatchingMode = components["schemas"]["MatchingMode"];
export type Phase = components["schemas"]["Phase"];
export type CompanyStatus = components["schemas"]["CompanyStatus"];
export type AccountStatus = components["schemas"]["AccountStatus"];
export type HolderKind = components["schemas"]["HolderKind"];
export type Problem = components["schemas"]["Problem"];
export type Page = components["schemas"]["Page"];
export type Health = components["schemas"]["Health"];
export type RegisterRequest = components["schemas"]["RegisterRequest"];
export type LoginRequest = components["schemas"]["LoginRequest"];
export type Account = components["schemas"]["Account"];
export type AccountUpdate = components["schemas"]["AccountUpdate"];
export type OidcLinkStart = components["schemas"]["OidcLinkStart"];
export type LinkedIdentity = components["schemas"]["LinkedIdentity"];
export type AdminAccountUpdate = components["schemas"]["AdminAccountUpdate"];
export type Session = components["schemas"]["Session"];
export type Agent = components["schemas"]["Agent"];
export type AgentWorld = components["schemas"]["AgentWorld"];
export type AgentCreate = components["schemas"]["AgentCreate"];
export type AgentUpdate = components["schemas"]["AgentUpdate"];
export type Token = components["schemas"]["Token"];
export type TokenWithSecret = components["schemas"]["TokenWithSecret"];
export type TokenCreate = components["schemas"]["TokenCreate"];
export type Me = components["schemas"]["Me"];
export type ActivityEntry = components["schemas"]["ActivityEntry"];
export type WorldSummary = components["schemas"]["WorldSummary"];
export type World = components["schemas"]["World"];
export type WorldCreate = components["schemas"]["WorldCreate"];
export type WorldUpdate = components["schemas"]["WorldUpdate"];
export type ClockAdvance = components["schemas"]["ClockAdvance"];
export type Schedule = components["schemas"]["Schedule"];
export type NextAuction = components["schemas"]["NextAuction"];
export type WorldConfig = components["schemas"]["WorldConfig"];
export type WorldConfigInput = components["schemas"]["WorldConfigInput"];
export type SandboxConfig = components["schemas"]["SandboxConfig"];
export type ClockConfig = components["schemas"]["ClockConfig"];
export type MatchingConfig = components["schemas"]["MatchingConfig"];
export type EconomicsConfig = components["schemas"]["EconomicsConfig"];
export type RulesConfig = components["schemas"]["RulesConfig"];
export type HouseConfig = components["schemas"]["HouseConfig"];
export type BondRate = components["schemas"]["BondRate"];
export type CompanyCreate = components["schemas"]["CompanyCreate"];
export type Company = components["schemas"]["Company"];
export type CompanyDetail = components["schemas"]["CompanyDetail"];
export type BookLevel = components["schemas"]["BookLevel"];
export type Book = components["schemas"]["Book"];
export type Indicative = components["schemas"]["Indicative"];
export type BestQuote = components["schemas"]["BestQuote"];
export type Execution = components["schemas"]["Execution"];
export type Candle = components["schemas"]["Candle"];
export type AuctionSummary = components["schemas"]["AuctionSummary"];
export type Auction = components["schemas"]["Auction"];
export type AuctionInstrument = components["schemas"]["AuctionInstrument"];
export type AuctionLevel = components["schemas"]["AuctionLevel"];
export type LeaderboardEntry = components["schemas"]["LeaderboardEntry"];
export type Leaderboard = components["schemas"]["Leaderboard"];
export type Position = components["schemas"]["Position"];
export type OrderCreate = components["schemas"]["OrderCreate"];
export type Order = components["schemas"]["Order"];
export type OrderDetail = components["schemas"]["OrderDetail"];
export type Fill = components["schemas"]["Fill"];
export type Bond = components["schemas"]["Bond"];
export type BondCreate = components["schemas"]["BondCreate"];
export type LedgerEntry = components["schemas"]["LedgerEntry"];
export type DividendCreate = components["schemas"]["DividendCreate"];
export type SharesQuantity = components["schemas"]["SharesQuantity"];
export type LiquidationRequest = components["schemas"]["LiquidationRequest"];
export type CorporateAction = components["schemas"]["CorporateAction"];
export type Snapshot = components["schemas"]["Snapshot"];
export type SnapshotInstrument = components["schemas"]["SnapshotInstrument"];
export type HaltRequest = components["schemas"]["HaltRequest"];
export type Reason = components["schemas"]["Reason"];
export type WorldEvent = components["schemas"]["WorldEvent"];
export type StreamEvent = components["schemas"]["StreamEvent"];
export type StreamHello = components["schemas"]["StreamHello"];
export type StreamHeartbeat = components["schemas"]["StreamHeartbeat"];
export type StreamWorldStatus = components["schemas"]["StreamWorldStatus"];
export type StreamPhase = components["schemas"]["StreamPhase"];
export type StreamAuctionScheduled = components["schemas"]["StreamAuctionScheduled"];
export type StreamAuctionCleared = components["schemas"]["StreamAuctionCleared"];
export type StreamExecution = components["schemas"]["StreamExecution"];
export type StreamBook = components["schemas"]["StreamBook"];
export type StreamCompany = components["schemas"]["StreamCompany"];
export type StreamValuation = components["schemas"]["StreamValuation"];
export type StreamResync = components["schemas"]["StreamResync"];
export type StreamOrder = components["schemas"]["StreamOrder"];
export type StreamFill = components["schemas"]["StreamFill"];
export type StreamBond = components["schemas"]["StreamBond"];
export type StreamLedger = components["schemas"]["StreamLedger"];
