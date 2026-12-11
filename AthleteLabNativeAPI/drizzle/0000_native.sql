CREATE TABLE native_sessions (
  digest TEXT PRIMARY KEY,
  owner TEXT NOT NULL,
  expires INTEGER NOT NULL
);
--> statement-breakpoint
CREATE INDEX idx_native_sessions_owner ON native_sessions(owner);
--> statement-breakpoint
CREATE INDEX idx_native_sessions_expires ON native_sessions(expires);
--> statement-breakpoint
CREATE TABLE native_secrets (
  owner TEXT NOT NULL,
  name TEXT NOT NULL,
  value TEXT NOT NULL,
  PRIMARY KEY(owner, name)
);
--> statement-breakpoint
CREATE TABLE native_pending (
  id TEXT PRIMARY KEY,
  owner TEXT NOT NULL,
  provider TEXT NOT NULL,
  value TEXT NOT NULL,
  expires INTEGER NOT NULL
);
--> statement-breakpoint
CREATE INDEX idx_native_pending_owner_provider ON native_pending(owner, provider);
--> statement-breakpoint
CREATE INDEX idx_native_pending_expires ON native_pending(expires);
--> statement-breakpoint
CREATE TABLE native_limits (
  id TEXT PRIMARY KEY,
  count INTEGER NOT NULL,
  expires INTEGER NOT NULL
);
--> statement-breakpoint
CREATE INDEX idx_native_limits_expires ON native_limits(expires);
