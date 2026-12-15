// Unit tests for the wipe guard (F-24): fresh in-progress
// operations block writes, stale/failed/completed ones do not,
// and a pre-migration server reads as no guard.
import { assertEquals, FakeDb } from "./test_helpers.ts";
import { isWipeInProgress } from "./wipe_guard.ts";

Deno.env.set("PARADISE_EDGE_TEST_MODE", "1");

function seedOp(db: FakeDb, state: string, updatedAt: string): void {
  db.seed("wipe_operations", [{
    id: "op-1",
    device_id: "device",
    state,
    updated_at: updatedAt,
  }]);
}

Deno.test("fresh pending/database_done wipe blocks writes", async () => {
  for (const state of ["pending", "database_done"]) {
    const db = new FakeDb();
    seedOp(db, state, new Date().toISOString());
    assertEquals(await isWipeInProgress(db), true, `${state} blocks`);
  }
});

Deno.test("failed/completed/stale wipe does not block writes", async () => {
  for (const state of ["failed", "completed"]) {
    const db = new FakeDb();
    seedOp(db, state, new Date().toISOString());
    assertEquals(await isWipeInProgress(db), false, `${state} is open`);
  }
  const db = new FakeDb();
  seedOp(
    db,
    "database_done",
    new Date(Date.now() - 31 * 60 * 1000).toISOString(),
  );
  assertEquals(await isWipeInProgress(db), false, "stale guard is open");
});

Deno.test("no wipe operation means no guard", async () => {
  const db = new FakeDb();
  assertEquals(await isWipeInProgress(db), false, "empty table is open");
});
