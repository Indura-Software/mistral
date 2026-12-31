import assert from "node:assert/strict";
import test from "node:test";
import { moves } from "../src/focus.ts";

const opened = { key: "zfs rpool/root" };
const still = { blocked: false, page: null, last: null, lost: false };

test("a system that opens by itself takes the keyboard from the list", () => {
  // The network unlocked it after the list was drawn, with the keyboard on that.
  assert.equal(moves({ ...still, page: opened }), true);
});

test("news about the disks leaves the keyboard where someone put it", () => {
  assert.equal(moves({ ...still, page: opened, last: opened }), false);
  assert.equal(moves(still), false);
});

test("opening the same system again takes it once more", () => {
  assert.equal(moves({ ...still, page: { ...opened }, last: opened }), true);
});

test("it waits while something is being done or asked", () => {
  assert.equal(moves({ blocked: true, page: opened, last: null, lost: true }), false);
});

test("it never stays on something that is gone", () => {
  assert.equal(moves({ ...still, lost: true }), true);
});
