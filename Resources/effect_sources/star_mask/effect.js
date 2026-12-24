// 星轨面具 — face-anchored constellation mask and short-lived star particles.
let smFrame = 0;

export function setup(ctx) {
  smFrame = 0;
  ctx.setUniform("color", ctx.params.color);
  ctx.setUniform("strength", ctx.params.strength);
  ctx.setUniform("extra0", 0);
}

export function onFrame(ctx) {
  smFrame++;
  const strength = Math.max(0, Math.min(1.5, ctx.params.strength || 0));
  const sparkle = ctx.params.sparkle !== false;
  ctx.setUniform("color", ctx.params.color);
  ctx.setUniform("strength", strength);
  ctx.setUniform("post.bloom", 0.42 + 0.14 * strength);
  ctx.setUniform("post.chromatic", 0.08);
  ctx.setUniform("post.distortion", 0.02);
  ctx.setUniform("post.jitter", 0);
  ctx.setUniform("active", 0);

  const face = ctx.face;
  if (!face || !(face.confidence > 0.2) || !face.center || !face.size) {
    ctx.setUniform("extra0", 0);
    return;
  }
  const size = Math.max(0.06, Math.max(face.size.x || 0, face.size.y || 0));
  ctx.setUniform("extra0", 1);
  ctx.setUniform("faceX", face.center.x);
  ctx.setUniform("faceY", face.center.y);
  ctx.setUniform("faceSize", size);
  ctx.setUniform("faceAngle", face.angle || 0);

  if (sparkle && smFrame % 2 === 0) {
    const angle = ctx.time * 0.93 + Math.random() * 0.45;
    const orbit = size * (0.62 + Math.random() * 0.18);
    const x = face.center.x + Math.cos(angle) * orbit;
    const y = face.center.y - size * 0.25 + Math.sin(angle) * orbit * 0.52;
    ctx.spawnParticle({
      x: x,
      y: y,
      vx: (Math.random() - 0.5) * 0.035,
      vy: -0.025 - Math.random() * 0.035,
      life: 0.45 + Math.random() * 0.45,
      size: 0.005 + Math.random() * 0.008 * Math.max(0.5, strength),
      color: "#FFFFFF",
      endColor: ctx.params.color,
      texture: "textures/spark.png"
    });
  }
}
