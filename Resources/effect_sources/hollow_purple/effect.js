// 虚式·茈 — gesture-driven built-in effect.
// All coordinates are normalized to the displayed frame (x right, y down).
const HP_IDLE = 0;
const HP_GATHER = 1;
const HP_CHARGING = 2;
const HP_FIRING = 3;
const HP_COOLDOWN = 4;
const HP_CHARGE_TIME = 0.30;
const HP_DROPOUT_GRACE = 0.12;
const HP_COOLDOWN_TIME = 0.80;
const HP_RELEASE_RESET = 0.25;
const HP_FIRE_DURATION = 1.25;
const HP_PUSH_SPEED = 0.55;

let hpState = HP_IDLE;
let hpStateSince = 0;
let hpChargingSince = 0;
let hpCooldownSince = 0;
let hpReleaseSince = 0;
let hpFireSince = 0;
let hpFireOrigin = { x: 0.5, y: 0.5 };
let hpFireDirection = { x: 0, y: -1 };
let hpBurstEmitted = false;
let hpPrevMid = null;
let hpPrevTime = 0;
let hpLastSeen = 0;
let hpWasGathering = false;
let hpHoldTime = 0;
let hpLastFrameTime = 0;

export function setup(ctx) {
  hpState = HP_IDLE;
  hpStateSince = ctx.time;
  hpChargingSince = 0;
  hpCooldownSince = 0;
  hpReleaseSince = 0;
  hpFireSince = 0;
  hpBurstEmitted = false;
  hpPrevMid = null;
  hpPrevTime = ctx.time;
  hpLastSeen = ctx.time;
  hpWasGathering = false;
  hpHoldTime = 0;
  hpLastFrameTime = ctx.time;
  resetVisuals(ctx);
}

function hpValidHand(hand) {
  if (!hand || typeof hand !== "object") return null;
  const tip = hand.points && hand.points[8];
  const palm = hand.palm;
  if (!tip || !palm) return null;
  if (!(tip.confidence > 0.25) || !(palm.confidence > 0.15)) return null;
  if (tip.x < 0 || tip.x > 1 || tip.y < 0 || tip.y > 1) return null;
  return {
    tip: tip,
    palm: palm,
    scale: Math.max(0.03, hand.scale || 0.12)
  };
}

function hpMeasure(ctx) {
  const valid = [];
  const hands = ctx.hands || [];
  const first = hpValidHand(hands[0]);
  if (first) valid.push(first);
  const second = hpValidHand(hands[1]);
  if (second) valid.push(second);
  if (valid.length < 2) {
    return { valid: false, count: valid.length };
  }
  const a = valid[0];
  const b = valid[1];
  const tipDistance = Math.hypot(a.tip.x - b.tip.x, a.tip.y - b.tip.y);
  const palmDistance = Math.hypot(a.palm.x - b.palm.x, a.palm.y - b.palm.y);
  const palmMid = {
    x: (a.palm.x + b.palm.x) / 2,
    y: (a.palm.y + b.palm.y) / 2
  };
  // Use palm centers rather than fingertips: Vision often merges two hands
  // into one detection when the fingertips overlap to form the orb.
  const threshold = Math.min(0.55, Math.max(0.16, (a.scale + b.scale) * 1.45));
  const exitThreshold = threshold * 1.35;
  return {
    valid: true,
    count: valid.length,
    tipDistance: tipDistance,
    palmDistance: palmDistance,
    threshold: threshold,
    exitThreshold: exitThreshold,
    palmMid: palmMid,
    separating: palmDistance > exitThreshold,
    a: a,
    b: b
  };
}

function hpReset() {
  hpState = HP_IDLE;
}

function hpEnter(ctx, nextState) {
  hpState = nextState;
  hpStateSince = ctx.time;
  if (nextState === HP_CHARGING) hpChargingSince = ctx.time;
  if (nextState === HP_GATHER) hpHoldTime = 0;
  if (nextState === HP_CHARGING) hpHoldTime = Math.max(hpHoldTime, HP_CHARGE_TIME);
  if (nextState === HP_COOLDOWN) {
    hpCooldownSince = ctx.time;
    hpReleaseSince = 0;
  }
  if (nextState === HP_IDLE) {
    hpWasGathering = false;
    hpHoldTime = 0;
  }
}

function resetVisuals(ctx) {
  ctx.setUniform("strength", ctx.params.strength);
  ctx.setUniform("color", ctx.params.color);
  ctx.setUniform("focusIntensity", 0);
  ctx.setUniform("focusRadius", 0.04);
  ctx.setUniform("focus2Intensity", 0);
  ctx.setUniform("focus2Radius", 0.04);
  ctx.setUniform("dirX", 0);
  ctx.setUniform("dirY", -1);
  ctx.setUniform("progress", 0);
  ctx.setUniform("active", 0);
  ctx.setUniform("post.bloom", 0.15);
  ctx.setUniform("post.chromatic", 0.08);
  ctx.setUniform("post.distortion", 0);
  ctx.setUniform("post.jitter", 0);
}

function emitInitialBurst(ctx, origin, direction) {
  const strength = Math.max(0, Math.min(2, ctx.params.strength || 1));
  const count = Math.floor(34 + 14 * strength);
  const perpendicular = { x: -direction.y, y: direction.x };
  Array.from({ length: count }, function (_, i) { return i; }).forEach(function (i) {
    const fan = ((i / Math.max(1, count - 1)) - 0.5) * 1.5;
    const speed = 0.10 + Math.random() * 0.36 * Math.max(0.5, strength);
    const cross = (Math.random() - 0.5) * 0.22;
    ctx.spawnParticle({
      x: origin.x + perpendicular.x * cross,
      y: origin.y + perpendicular.y * cross,
      vx: direction.x * speed + perpendicular.x * fan * speed * 0.65,
      vy: direction.y * speed + perpendicular.y * fan * speed * 0.65,
      life: 0.55 + Math.random() * 0.75,
      size: 0.008 + Math.random() * 0.020 * Math.max(0.6, strength),
      color: "#F2E8FF",
      endColor: ctx.params.color
    });
  });
}

function hpApply(ctx, m, dt) {
  const frameDt = Math.max(0, Math.min(ctx.time - hpLastFrameTime, 0.1));
  hpLastFrameTime = ctx.time;
  const strength = Math.max(0, Math.min(2, ctx.params.strength || 1));
  const glow = ctx.params.glow !== false;
  ctx.setUniform("strength", strength);
  ctx.setUniform("color", ctx.params.color);
  ctx.setUniform("post.bloom", glow ? 0.72 : 0.12);
  ctx.setUniform("post.chromatic", hpState === HP_FIRING ? 0.55 : 0.16);
  ctx.setUniform("post.distortion", hpState === HP_CHARGING ? 0.18 : hpState === HP_FIRING ? 0.36 : 0);
  ctx.setUniform("post.jitter", hpState === HP_FIRING ? 0.35 : 0);

  if (m.valid) {
    hpLastSeen = ctx.time;
    hpWasGathering = m.palmDistance < m.threshold;
  } else {
    hpWasGathering = false;
  }

  switch (hpState) {
    case HP_IDLE:
      ctx.setUniform("active", 0);
      ctx.setUniform("focusIntensity", 0);
      ctx.setUniform("focus2Intensity", 0);
      if (m.valid && m.palmDistance < m.threshold) hpEnter(ctx, HP_GATHER);
      break;

    case HP_GATHER:
      if (!m.valid) {
        if (ctx.time - hpLastSeen > HP_DROPOUT_GRACE) hpEnter(ctx, HP_IDLE);
      } else if (!m.separating) {
        hpHoldTime += frameDt;
        const hold = hpHoldTime;
        const hint = Math.min(0.65, hold / HP_CHARGE_TIME);
        ctx.setUniform("focusX", m.palmMid.x);
        ctx.setUniform("focusY", m.palmMid.y);
        ctx.setUniform("focusRadius", 0.035 + hint * 0.035);
        ctx.setUniform("focusIntensity", 0.18 + hint * 0.22);
        ctx.setUniform("active", 0);
        if (hold >= HP_CHARGE_TIME) hpEnter(ctx, HP_CHARGING);
      } else {
        hpEnter(ctx, HP_IDLE);
      }
      break;

    case HP_CHARGING: {
      if (!m.valid) {
        if (ctx.time - hpLastSeen > HP_DROPOUT_GRACE) hpEnter(ctx, HP_IDLE);
        break;
      }
      hpHoldTime += frameDt;
      const charge = Math.min(1, Math.max(0, (hpHoldTime - HP_CHARGE_TIME) / 0.70));
      ctx.setUniform("focusX", m.palmMid.x);
      ctx.setUniform("focusY", m.palmMid.y);
      ctx.setUniform("focusRadius", 0.055 + 0.085 * charge);
      ctx.setUniform("focusIntensity", 0.70 + 0.30 * charge);
      ctx.setUniform("active", 0);

      const previous = hpPrevMid;
      let velocity = { x: 0, y: 0 };
      let speed = 0;
      if (previous) {
        velocity = {
          x: (m.palmMid.x - previous.x) / Math.max(0.001, dt),
          y: (m.palmMid.y - previous.y) / Math.max(0.001, dt)
        };
        speed = Math.hypot(velocity.x, velocity.y);
      }
      const pushing = speed > HP_PUSH_SPEED && m.separating;
      if (pushing) {
        let direction = { x: velocity.x / speed, y: velocity.y / speed };
        if (!isFinite(direction.x) || !isFinite(direction.y)) direction = { x: 0, y: -1 };
        hpFireOrigin = { x: m.palmMid.x, y: m.palmMid.y };
        hpFireDirection = direction;
        hpFireSince = ctx.time;
        hpBurstEmitted = true;
        hpEnter(ctx, HP_FIRING);
        emitInitialBurst(ctx, hpFireOrigin, hpFireDirection);
        ctx.playSound("audio/boom.m4a");
        ctx.setUniform("dirX", direction.x);
        ctx.setUniform("dirY", direction.y);
        ctx.setUniform("progress", 0);
        ctx.setUniform("active", 1);
        ctx.setUniform("focus2X", hpFireOrigin.x);
        ctx.setUniform("focus2Y", hpFireOrigin.y);
        ctx.setUniform("focus2Intensity", 1);
        ctx.setUniform("focus2Radius", 0.10 + 0.05 * strength);
      }
      break;
    }

    case HP_FIRING: {
      const progress = Math.min(1, (ctx.time - hpFireSince) / HP_FIRE_DURATION);
      const travel = progress * 0.82;
      ctx.setUniform("dirX", hpFireDirection.x);
      ctx.setUniform("dirY", hpFireDirection.y);
      ctx.setUniform("progress", progress);
      ctx.setUniform("active", progress < 1 ? 1 : 0);
      ctx.setUniform("focusIntensity", Math.max(0, 0.75 - progress * 2.0));
      ctx.setUniform("focus2X", hpFireOrigin.x + hpFireDirection.x * travel);
      ctx.setUniform("focus2Y", hpFireOrigin.y + hpFireDirection.y * travel);
      ctx.setUniform("focus2Radius", (0.13 + 0.06 * strength) * (1 - progress * 0.45));
      ctx.setUniform("focus2Intensity", 1 - Math.max(0, progress - 0.72) * 2.2);
      if (progress >= 1) {
        hpEnter(ctx, HP_COOLDOWN);
        ctx.setUniform("active", 0);
      }
      break;
    }

    case HP_COOLDOWN:
      ctx.setUniform("active", 0);
      ctx.setUniform("focusIntensity", 0);
      ctx.setUniform("focus2Intensity", 0);
      if (!hpWasGathering) {
        if (hpReleaseSince === 0) hpReleaseSince = ctx.time;
      } else {
        hpReleaseSince = 0;
      }
      if (ctx.time - hpCooldownSince >= HP_COOLDOWN_TIME &&
          hpReleaseSince > 0 && ctx.time - hpReleaseSince >= HP_RELEASE_RESET) {
        hpEnter(ctx, HP_IDLE);
      }
      break;
  }
}

export function onFrame(ctx) {
  const dt = Math.max(0.001, Math.min(ctx.dt || 0.016, 0.1));
  const m = hpMeasure(ctx);
  hpApply(ctx, m, dt);
  if (m.valid) {
    hpPrevMid = m.palmMid;
    hpPrevTime = ctx.time;
  } else {
    hpPrevMid = null;
  }
  // Diagnostic channels (ignored by the shipped shader): tip distance,
  // threshold, valid hand count, state machine state.
  ctx.setUniform("extra0", m.valid ? m.palmDistance : -1);
  ctx.setUniform("extra1", m.valid ? m.threshold : -1);
  ctx.setUniform("extra2", m.count);
  ctx.setUniform("extra3", hpState);
}
