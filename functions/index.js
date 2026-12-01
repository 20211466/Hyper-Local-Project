"use strict";

const {createHash, randomUUID} = require("node:crypto");
const {initializeApp} = require("firebase-admin/app");
const {getFirestore, Timestamp, FieldValue} = require("firebase-admin/firestore");
const {getMessaging} = require("firebase-admin/messaging");
const {onDocumentCreated, onDocumentUpdated} = require("firebase-functions/v2/firestore");
const {onSchedule} = require("firebase-functions/v2/scheduler");
const {logger} = require("firebase-functions");
const policy = require("./policy");
const {deliverOnce} = require("./delivery");
const {getAddedParticipantIds} = require("./participant_changes");

initializeApp();
const db = getFirestore();
const messaging = getMessaging();
const region = "asia-northeast3";
const invalidTokens = new Set([
  "messaging/registration-token-not-registered",
  "messaging/invalid-registration-token",
]);

async function notify(meetingId, uid, type, expectedStart) {
  const key = createHash("sha256")
    .update(JSON.stringify([meetingId, uid, type, expectedStart ?? "created"]))
    .digest("hex");
  const ledger = db.collection("meeting_notification_deliveries").doc(key);
  const meetingRef = db.collection("meetings").doc(meetingId);
  const userRef = db.collection("users").doc(uid);
  const settingsRef = userRef.collection("private").doc("notificationSettings");
  const owner = randomUUID();

  return deliverOnce({
    reserve: () => db.runTransaction(async (transaction) => {
      const [sentSnap, meetingSnap, userSnap, settingsSnap] = await Promise.all([
        transaction.get(ledger), transaction.get(meetingRef),
        transaction.get(userRef), transaction.get(settingsRef),
      ]);
      const now = Date.now();
      const sent = sentSnap.data();
      const user = userSnap.data();
      if (sent?.status === "sent") return null;
      if (sent?.status === "invalid-token" && sent.invalidToken === user?.fcmToken) return null;
      if (policy.millis(sent?.leaseUntil) > now) {
        const error = new Error("다른 실행이 같은 알림을 전송 중입니다.");
        error.code = "notification/in-flight";
        throw error;
      }
      const meeting = meetingSnap.data();
      const settings = settingsSnap.data();
      const eligible = type === "interest_meeting"
        ? policy.interested(meeting, user, settings, uid, now)
        : policy.reminder(meeting, user, settings, uid, now, expectedStart);
      if (!eligible || typeof user.fcmToken !== "string" || !user.fcmToken) return null;
      transaction.set(ledger, {
        owner, meetingId, uid, type, status: "sending",
        leaseUntil: Timestamp.fromMillis(now + 2 * policy.MINUTE),
        updatedAt: FieldValue.serverTimestamp(),
      });
      return {token: user.fcmToken, meeting};
    }),
    send: async ({token, meeting}) => {
      const ttl = type === "meeting_reminder"
        ? Math.max(1, expectedStart - Date.now())
        : 10 * policy.MINUTE;
      const title = type === "interest_meeting" ? "관심 모임이 생겼어요!" : "모임 시작 전 알림";
      const remaining = Math.max(1, Math.ceil((expectedStart - Date.now()) / policy.MINUTE));
      const body = type === "interest_meeting"
        ? `근처에 '${String(meeting.title ?? "새 모임").slice(0, 80)}' 모임이 생성됐어요.`
        : `'${String(meeting.title ?? "참여한 모임").slice(0, 80)}' 모임이 약 ${remaining}분 후 시작돼요.`;
      return messaging.send({
        token,
        notification: {title, body},
        data: {type, meetingId, recipientUid: uid, eventId: key},
        android: {
          priority: "high", ttl,
          notification: {channelId: "lightning_app_channel", tag: key},
        },
        apns: {
          headers: {
            "apns-collapse-id": key,
            "apns-expiration": String(Math.floor((Date.now() + ttl) / 1000)),
          },
          payload: {aps: {sound: "default"}},
        },
      });
    },
    finish: (_, messageId) => db.runTransaction(async (transaction) => {
      const snapshot = await transaction.get(ledger);
      if (snapshot.data()?.owner !== owner) return;
      transaction.update(ledger, {
        status: "sent", messageId, sentAt: FieldValue.serverTimestamp(),
        leaseUntil: FieldValue.delete(),
      });
    }),
    release: ({token}, error) => db.runTransaction(async (transaction) => {
      const [snapshot, userSnap] = await Promise.all([
        transaction.get(ledger), transaction.get(userRef),
      ]);
      if (snapshot.data()?.owner !== owner || snapshot.data()?.status === "sent") return;
      const invalid = invalidTokens.has(error.code);
      // 이미 전송한 뒤 finish만 실패했다면 lease를 유지해 즉시 재발송하지 않습니다.
      transaction.update(ledger, {
        status: invalid ? "invalid-token" : "retry",
        ...(invalid ? {invalidToken: token, leaseUntil: FieldValue.delete()} : {}),
        lastError: String(error.code ?? "unknown"),
        updatedAt: FieldValue.serverTimestamp(),
      });
      if (invalid && userSnap.data()?.fcmToken === token) {
        transaction.update(userRef, {fcmToken: FieldValue.delete()});
      }
    }),
  });
}

async function notifyBatch(items, makeArgs) {
  let failed = false;
  for (let i = 0; i < items.length; i += 5) {
    const results = await Promise.allSettled(
      items.slice(i, i + 5).map((item) => notify(...makeArgs(item))),
    );
    for (const result of results) {
      if (result.status === "rejected") {
        if (!invalidTokens.has(result.reason?.code)) failed = true;
        logger.error("모임 알림 전송 실패", {code: result.reason?.code ?? "unknown"});
      }
    }
  }
  return failed;
}

exports.notifyInterestedMeeting = onDocumentCreated({
  document: "meetings/{meetingId}", region, retry: true, timeoutSeconds: 540,
}, async (event) => {
  const data = event.data?.data();
  if (!data || typeof data.category !== "string" ||
      Date.now() - Date.parse(event.time) > 10 * policy.MINUTE) return;
  let cursor;
  let failed = false;
  while (true) {
    let query = db.collection("users")
      .where("preferredCategories", "array-contains", data.category)
      .orderBy("__name__").limit(100);
    if (cursor) query = query.startAfter(cursor);
    const page = await query.get();
    failed = (await notifyBatch(page.docs, (user) => [
      event.params.meetingId, user.id, "interest_meeting",
    ])) || failed;
    if (page.size < 100) break;
    cursor = page.docs[page.docs.length - 1];
  }
  if (failed) throw new Error("관심 모임 알림 일부 실패: 재시도 필요");
});


/**
 * 새 채팅 메시지를 모임 참여자에게 전송합니다.
 * - 보낸 사람, 이미 방에서 나간 사람, 발신자를 차단한 사람은 제외합니다.
 * - users/{uid}/private/notificationSettings.chatEnabled가 false이면 제외합니다.
 * - 메시지 ID + 수신자 UID를 기준으로 중복 전송을 막습니다.
 */
async function notifyChatRecipient({
  roomId, messageId, recipientUid, senderId, senderName, messageText,
}) {
  const key = createHash("sha256")
    .update(JSON.stringify([roomId, messageId, recipientUid, "chat_message"]))
    .digest("hex");
  const ledger = db.collection("chat_message_notification_deliveries").doc(key);
  const roomRef = db.collection("chatRooms").doc(roomId);
  const userRef = db.collection("users").doc(recipientUid);
  const settingsRef = userRef.collection("private").doc("notificationSettings");
  const owner = randomUUID();

  return deliverOnce({
    reserve: () => db.runTransaction(async (transaction) => {
      const [sentSnap, roomSnap, userSnap, settingsSnap] = await Promise.all([
        transaction.get(ledger), transaction.get(roomRef),
        transaction.get(userRef), transaction.get(settingsRef),
      ]);
      const sent = sentSnap.data();
      const user = userSnap.data();
      if (sent?.status === "sent") return null;
      if (sent?.status === "invalid-token" && sent.invalidToken === user?.fcmToken) return null;
      if (policy.millis(sent?.leaseUntil) > Date.now()) {
        const error = new Error("다른 실행이 같은 채팅 알림을 전송 중입니다.");
        error.code = "notification/in-flight";
        throw error;
      }

      const room = roomSnap.data();
      const settings = settingsSnap.data();
      const members = Array.isArray(room?.members) ? room.members : [];
      const blockedUsers = Array.isArray(user?.blockedUsers) ? user.blockedUsers : [];
      if (!roomSnap.exists || !members.includes(recipientUid) ||
          !members.includes(senderId) || blockedUsers.includes(senderId) ||
          settings?.chatEnabled === false ||
          typeof user?.fcmToken !== "string" || !user.fcmToken) {
        return null;
      }

      transaction.set(ledger, {
        owner, roomId, messageId, recipientUid, senderId,
        type: "chat_message", status: "sending",
        leaseUntil: Timestamp.fromMillis(Date.now() + 2 * policy.MINUTE),
        updatedAt: FieldValue.serverTimestamp(),
      });
      return {token: user.fcmToken, roomTitle: String(room.title ?? "모임 채팅")};
    }),
    send: async ({token, roomTitle}) => {
      const preview = String(messageText ?? "").trim().replace(/\s+/g, " ").slice(0, 90);
      const body = preview
        ? `${String(senderName || "참여자").slice(0, 30)}: ${preview}`
        : `${String(senderName || "참여자").slice(0, 30)}님이 메시지를 보냈어요.`;
      const ttl = 24 * 60 * 60 * 1000;
      return messaging.send({
        token,
        notification: {
          title: `${roomTitle.slice(0, 60)} · 새 메시지`,
          body,
        },
        data: {
          type: "chat_message",
          meetingId: roomId,
          roomId,
          recipientUid,
          eventId: key,
        },
        android: {
          priority: "high", ttl,
          notification: {channelId: "lightning_app_channel", tag: key},
        },
        apns: {
          headers: {
            "apns-collapse-id": key,
            "apns-expiration": String(Math.floor((Date.now() + ttl) / 1000)),
          },
          payload: {aps: {sound: "default"}},
        },
      });
    },
    finish: (_, messageIdFromFcm) => db.runTransaction(async (transaction) => {
      const snapshot = await transaction.get(ledger);
      if (snapshot.data()?.owner !== owner) return;
      transaction.update(ledger, {
        status: "sent", fcmMessageId: messageIdFromFcm,
        sentAt: FieldValue.serverTimestamp(),
        leaseUntil: FieldValue.delete(),
      });
    }),
    release: ({token}, error) => db.runTransaction(async (transaction) => {
      const [snapshot, userSnap] = await Promise.all([
        transaction.get(ledger), transaction.get(userRef),
      ]);
      if (snapshot.data()?.owner !== owner || snapshot.data()?.status === "sent") return;
      const invalid = invalidTokens.has(error.code);
      transaction.update(ledger, {
        status: invalid ? "invalid-token" : "retry",
        ...(invalid ? {invalidToken: token, leaseUntil: FieldValue.delete()} : {}),
        lastError: String(error.code ?? "unknown"),
        updatedAt: FieldValue.serverTimestamp(),
      });
      if (invalid && userSnap.data()?.fcmToken === token) {
        transaction.update(userRef, {fcmToken: FieldValue.delete()});
      }
    }),
  });
}

exports.notifyChatMessage = onDocumentCreated({
  document: "chatRooms/{roomId}/messages/{messageId}",
  region,
  retry: true,
  timeoutSeconds: 540,
}, async (event) => {
  const message = event.data?.data();
  if (!message || typeof message.senderId !== "string" ||
      !message.senderId || message.senderId === "ai_fairy") return;

  const roomId = event.params.roomId;
  const roomSnap = await db.collection("chatRooms").doc(roomId).get();
  if (!roomSnap.exists) return;
  const room = roomSnap.data() ?? {};
  const members = Array.isArray(room.members) ? [...new Set(room.members)] : [];
  if (!members.includes(message.senderId)) return;

  const recipients = members.filter((uid) =>
    typeof uid === "string" && uid && uid !== message.senderId && !uid.includes("/"),
  );
  let failed = false;
  for (let i = 0; i < recipients.length; i += 5) {
    const results = await Promise.allSettled(
      recipients.slice(i, i + 5).map((recipientUid) => notifyChatRecipient({
        roomId,
        messageId: event.params.messageId,
        recipientUid,
        senderId: message.senderId,
        senderName: message.senderName,
        messageText: message.text,
      })),
    );
    for (const result of results) {
      if (result.status === "rejected") {
        if (!invalidTokens.has(result.reason?.code)) failed = true;
        logger.error("채팅 메시지 알림 전송 실패", {
          code: result.reason?.code ?? "unknown",
          roomId,
          messageId: event.params.messageId,
        });
      }
    }
  }
  if (failed) throw new Error("채팅 메시지 알림 일부 실패: 재시도 필요");
});

/**
 * 모임 participants 배열에 새 UID가 추가되면 방장에게 푸시를 보냅니다.
 * 일반 참여와 대기자 자동 승격은 모두 participants 추가로 기록되므로 함께 감지합니다.
 * - 모임 생성 직후의 기존 참여자 목록은 onDocumentUpdated 대상이 아니므로 알림을 보내지 않습니다.
 * - 참여 취소/대기 신청처럼 participants에 새 UID가 추가되지 않은 변경은 무시합니다.
 * - 방장 본인은 수신 대상에서 제외하고, event.id + 참여자 UID로 중복 전송을 방지합니다.
 */
async function notifyMeetingJoinCreator({meetingId, creatorUid, joinedUid, eventId}) {
  if (!meetingId || !creatorUid || !joinedUid || creatorUid === joinedUid) return false;

  const key = createHash("sha256")
    .update(JSON.stringify([meetingId, eventId, creatorUid, joinedUid, "meeting_join"]))
    .digest("hex");
  const ledger = db.collection("meeting_join_notification_deliveries").doc(key);
  const meetingRef = db.collection("meetings").doc(meetingId);
  const creatorRef = db.collection("users").doc(creatorUid);
  const joinedUserRef = db.collection("users").doc(joinedUid);
  const owner = randomUUID();

  return deliverOnce({
    reserve: () => db.runTransaction(async (transaction) => {
      const [sentSnap, meetingSnap, creatorSnap, joinedUserSnap] = await Promise.all([
        transaction.get(ledger),
        transaction.get(meetingRef),
        transaction.get(creatorRef),
        transaction.get(joinedUserRef),
      ]);

      const sent = sentSnap.data();
      const creator = creatorSnap.data();
      const now = Date.now();
      if (sent?.status === "sent") return null;
      if (sent?.status === "invalid-token" && sent.invalidToken === creator?.fcmToken) return null;
      if (policy.millis(sent?.leaseUntil) > now) {
        const error = new Error("다른 실행이 같은 참여 알림을 전송 중입니다.");
        error.code = "notification/in-flight";
        throw error;
      }

      const meeting = meetingSnap.data();
      const currentParticipants = Array.isArray(meeting?.participants)
        ? meeting.participants
        : [];

      // 처리 대기 중 참여가 취소되었거나 모임이 취소된 경우에는 오래된 알림을 보내지 않습니다.
      if (!meetingSnap.exists || meeting.creatorId !== creatorUid ||
          !currentParticipants.includes(joinedUid) || policy.cancelled(meeting) ||
          !creatorSnap.exists || typeof creator?.fcmToken !== "string" || !creator.fcmToken) {
        return null;
      }

      transaction.set(ledger, {
        owner,
        meetingId,
        creatorUid,
        joinedUid,
        eventId,
        type: "meeting_join",
        status: "sending",
        leaseUntil: Timestamp.fromMillis(now + 2 * policy.MINUTE),
        updatedAt: FieldValue.serverTimestamp(),
      });

      const joinedUser = joinedUserSnap.data() ?? {};
      const joinedName = String(
        joinedUser.displayName ?? joinedUser.nickname ?? "새 참여자",
      ).trim().slice(0, 30) || "새 참여자";

      return {
        token: creator.fcmToken,
        meetingTitle: String(meeting.title ?? "내 모임").slice(0, 60),
        joinedName,
      };
    }),
    send: async ({token, meetingTitle, joinedName}) => {
      const ttl = 24 * 60 * 60 * 1000;
      return messaging.send({
        token,
        notification: {
          title: "새 참여자가 들어왔어요!",
          body: `${joinedName}님이 '${meetingTitle}' 모임에 참여했어요.`,
        },
        data: {
          type: "meeting_join",
          meetingId,
          recipientUid: creatorUid,
          joinedUid,
          eventId: key,
        },
        android: {
          priority: "high",
          ttl,
          notification: {channelId: "lightning_app_channel", tag: key},
        },
        apns: {
          headers: {
            "apns-collapse-id": key,
            "apns-expiration": String(Math.floor((Date.now() + ttl) / 1000)),
          },
          payload: {aps: {sound: "default"}},
        },
      });
    },
    finish: (_, messageId) => db.runTransaction(async (transaction) => {
      const snapshot = await transaction.get(ledger);
      if (snapshot.data()?.owner !== owner) return;
      transaction.update(ledger, {
        status: "sent",
        messageId,
        sentAt: FieldValue.serverTimestamp(),
        leaseUntil: FieldValue.delete(),
      });
    }),
    release: ({token}, error) => db.runTransaction(async (transaction) => {
      const [snapshot, creatorSnap] = await Promise.all([
        transaction.get(ledger),
        transaction.get(creatorRef),
      ]);
      if (snapshot.data()?.owner !== owner || snapshot.data()?.status === "sent") return;
      const invalid = invalidTokens.has(error.code);
      transaction.update(ledger, {
        status: invalid ? "invalid-token" : "retry",
        ...(invalid ? {invalidToken: token, leaseUntil: FieldValue.delete()} : {}),
        lastError: String(error.code ?? "unknown"),
        updatedAt: FieldValue.serverTimestamp(),
      });
      if (invalid && creatorSnap.data()?.fcmToken === token) {
        transaction.update(creatorRef, {fcmToken: FieldValue.delete()});
      }
    }),
  });
}

exports.notifyMeetingParticipantJoined = onDocumentUpdated({
  document: "meetings/{meetingId}",
  region,
  retry: true,
  timeoutSeconds: 540,
}, async (event) => {
  const before = event.data?.before?.data();
  const after = event.data?.after?.data();
  if (!before || !after) return;

  const creatorUid = typeof after.creatorId === "string" ? after.creatorId : "";
  // 방장 계정이 바뀌는 업데이트는 참여 알림으로 처리하지 않습니다.
  if (!creatorUid || before.creatorId !== creatorUid) return;

  const addedParticipantUids = getAddedParticipantIds(
    before.participants,
    after.participants,
    creatorUid,
  );
  if (addedParticipantUids.length === 0) return;

  const results = await Promise.allSettled(
    addedParticipantUids.map((joinedUid) => notifyMeetingJoinCreator({
      meetingId: event.params.meetingId,
      creatorUid,
      joinedUid,
      eventId: event.id,
    })),
  );

  let failed = false;
  for (const result of results) {
    if (result.status === "rejected") {
      if (!invalidTokens.has(result.reason?.code)) failed = true;
      logger.error("모임 참여 알림 전송 실패", {
        code: result.reason?.code ?? "unknown",
        meetingId: event.params.meetingId,
      });
    }
  }
  if (failed) throw new Error("모임 참여 알림 전송 실패: 재시도 필요");
});

exports.notifyUpcomingMeetings = onSchedule({
  schedule: "every 1 minutes", timeZone: "Asia/Seoul", region,
  timeoutSeconds: 540, maxInstances: 1,
}, async () => {
  const now = Date.now();
  let cursor;
  while (true) {
    let query = db.collection("meetings")
      .where("startsAt", ">", Timestamp.fromMillis(now))
      .where("startsAt", "<=", Timestamp.fromMillis(now + 30 * policy.MINUTE))
      .orderBy("startsAt").limit(100);
    if (cursor) query = query.startAfter(cursor);
    const page = await query.get();
    for (const meeting of page.docs) {
      const data = meeting.data();
      const participants = Array.isArray(data.participants)
        ? [...new Set(data.participants.filter((id) => typeof id === "string" && id && !id.includes("/")))]
        : [];
      await notifyBatch(participants, (uid) => [
        meeting.id, uid, "meeting_reminder", policy.millis(data.startsAt),
      ]);
    }
    if (page.size < 100) break;
    cursor = page.docs[page.docs.length - 1];
  }
});
