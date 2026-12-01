"use strict";

/** Returns newly added participant UIDs, excluding the meeting creator. */
function getAddedParticipantIds(beforeParticipants, afterParticipants, creatorUid) {
  const validUid = (value) =>
    typeof value === "string" && value.trim().length > 0 && !value.includes("/");
  const before = new Set(
    (Array.isArray(beforeParticipants) ? beforeParticipants : []).filter(validUid),
  );
  const after = Array.isArray(afterParticipants) ? afterParticipants : [];
  const seen = new Set();
  const added = [];

  for (const uid of after) {
    if (!validUid(uid) || uid === creatorUid || before.has(uid) || seen.has(uid)) continue;
    seen.add(uid);
    added.push(uid);
  }
  return added;
}

module.exports = {getAddedParticipantIds};
