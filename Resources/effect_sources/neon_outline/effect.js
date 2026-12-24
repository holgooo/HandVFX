// 霓虹轮廓 — person segmentation driven neon rim.
export function setup(ctx) {
  ctx.setUniform("strength", ctx.params.intensity);
  ctx.setUniform("color", ctx.params.color);
  ctx.setUniform("post.bloom", 0.5);
  ctx.setUniform("post.chromatic", 0.2);
}

export function onFrame(ctx) {
  const intensity = Math.max(0, Math.min(1.5, ctx.params.intensity || 0));
  const glow = ctx.params.glow !== false;
  ctx.setUniform("strength", intensity);
  ctx.setUniform("color", ctx.params.color);
  ctx.setUniform("post.bloom", glow ? 0.56 + 0.18 * intensity : 0.08);
  ctx.setUniform("post.chromatic", 0.18 + 0.08 * intensity);
  ctx.setUniform("post.distortion", 0.025);
  ctx.setUniform("post.jitter", 0);
  ctx.setUniform("active", 0);
  if (ctx.segmentation && ctx.segmentation.available) {
    const b = ctx.segmentation.bounds;
    ctx.setUniform("focusX", b.x + b.width * 0.5);
    ctx.setUniform("focusY", b.y + b.height * 0.45);
    ctx.setUniform("focusRadius", Math.max(0.1, Math.max(b.width, b.height) * 0.55));
    ctx.setUniform("focusIntensity", ctx.segmentation.coverage);
  } else {
    ctx.setUniform("focusIntensity", 0);
  }
}
