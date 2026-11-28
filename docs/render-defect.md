# Render defect: characters drew as spikes — solved

Recorded 2026-10-20 from driven runs of `out/build/linux-release/FuzionFrenzy`.
Superseded the earlier reading of this defect as "every 3-D draw is edges only"; that
description came from character-select frames where the only 3-D on screen was skinned
characters, and those were the broken thing, not the fill mode.

## What was on screen

Characters rendered as a fan of thin spikes radiating from one point: the shapes were
positioned correctly in the frame and the 2-D art, text and HUD around them were right.
`out/shots/before_55s_zoom.png` is the character-select roster in that state;
`out/shots/fx_55s_zoom.png` is the same screen after the fix.

A fan of spikes converging on one point is the signature of a vertex that should have been
placed by a bone transform and instead got the zero matrix: every vertex whose bone is
missing collapses to the origin, and the triangles joining it to the vertices that did
transform stretch out as slivers.

## Two readings ruled out first

- **Fill mode.** `vulkan.cpp` picks `VK_POLYGON_MODE_LINE` only when the pipeline key's
  `fill` is `0x1B01` (`D3DFILL_WIREFRAME`). A probe at present time logged
  `g_state.rs[kRsFillMode]` as `0x1B02` (`D3DFILL_SOLID`), and a probe over the first 24
  pipelines the title built showed `fill=1B02` on every one. Nothing asked for wireframe.
- **Draw topology.** The same pipeline probe showed `topo=2` (triangles) on 20 of 24
  pipelines. The geometry was being drawn as triangles.

## Cause

A vertex-constant upload on the NV2A is

    [0x41EA4, register + 96]  then  [(dwords << 18) | 0xB80, data...]

and the load register the data lands in **advances by one per four dwords written**, across
as many packets as the upload needs. One packet carries at most the 32 dwords of methods
`0xB80..0xBFC`, which is eight registers.

`Walk` in `sdk/runtime/xdk/d3d8.cpp` required the `0x41EA4` header on every constant packet.
A world transform is four registers, fits one packet, and survived. A skinning palette is
tens of registers, so it arrived as several packets of which only the first followed a
`0x41EA4`; every continuation fell through to the generic method path, which logs the method
once and discards the values. Characters therefore kept only the first eight registers of
their palette and every other bone stayed at the zero matrix.

The walker now tracks the load register as device state, exactly as the hardware does.

## Evidence it is fixed

| Measure | Before | After |
| --- | --- | --- |
| Packets `Walk` discarded, Military Base arena | 33 | 1 (method `0x1710`, a single unrelated one-value packet) |
| Character select | spikes from a point | fully skinned, textured figures |

`out/shots/fx_55s_zoom.png` and `out/shots/pass_55s_zoom.png` show Jet, Geena and Samson
rendering correctly; `out/shots/deep_90s.png` shows a solid, textured arena in play.

## The white arena floor: cause found, fix not yet proven on the scene

One arena's floor shaded flat `(255,255,255)` while every object standing on it textured and
shaded correctly — `out/shots/speed_125s.png`, where 313,545 of 320,000 pixels sampled in the
middle of the frame are pure white.

What a frame capture of that scene showed (`XBE_CAPTURE_DIR`, F3 path):

- The title clears two 128x128 off-screen surfaces to opaque white and submits 271 draws into
  them. Those surfaces came out **100.0%** white: not one of the draws painted a pixel.
- The floor samples those surfaces, so it takes their clear colour.
- In healthy scenes the equivalent surfaces are 256x256 and come out 94-96% white, which is
  what a mostly-unshadowed pass should look like.

Ruled out along the way, each by measurement: the renderer's per-draw reuse caches (eight
gameplay frames with every cache disabled gave a worst case of 2.5% pure white against 2.1%
with them all enabled); a missing palette (P8 is used in nearly every gameplay frame and the
count of P8 binds with no palette was 0 over a 240 s run); an unbound texture falling back to
white (`nullImage_` is cleared to black); and the texel decoders for the formats in play
(0x02, 0x06, 0x0B, 0x12).

The cause is an ordering hazard in the ultrawide centring. `FrameCentreShift` decides whether
to shift by looking at the surface bound **at the moment the constant is stored**
(`gpu::SurfaceSize(g_state.rt ...)`), and the shift was baked into the stored constant. A title
that writes its fold and screen constants while the frame is still bound and only then switches
to the off-screen surface they were meant for gets the frame's shift applied to an off-screen
pass, which pushes its geometry off its own target: it draws nothing and the surface keeps its
clear colour. `CentreVsConstant` now keeps the value the title actually wrote, and
`RecentreVsConstants` re-derives the shifted value whenever the bound surface changes.

**What is proven:** the hazard is real and is fixed, and the fix does not regress the widened
frame — `out/shots/rc_215s.png` is a fully textured, correctly centred arena, and a 200 s driven
run reports 0 skipped draws at a mean of 59.7 fps. **What is not proven:** that this was the
cause of the white floor. That scene was only ever reproduced once, before the fix; across
roughly 25 minutes of driven play afterwards it has not recurred, but absence over eleven
sampled frames and two 450 s capture runs is not the same as a demonstrated repair.

## The white arena floor: solved (2026-11-28)

Reproduced on demand on the macOS build in the **Rhythm** minigame (packages `scratch*.xbp`):
floor, walls and sky flat white behind correctly textured characters and HUD. This was a
different mechanism from the off-screen-surface reading above - that frame used no off-screen
targets at all, every one of its ~3,600 draws going straight to the back buffer.

**Cause.** The floor and walls are lit fixed-function draws with stage 0 `MODULATE2X` (texture
× diffuse) and stage 1 `BLENDTEXTUREALPHA` toward a reflection map whose coordinates are
generated from the normals. The title leaves stage 1's texture unbound. The SDK's pixel shader
generator (`sdk/runtime/gpu/shaders.cpp`) stood an unbound stage in as opaque white, so stage 1
computed `lerp(cur, (1,1,1), 1)` and replaced every pixel with white. On the console the empty
stage changes nothing.

**Fix** (SDK `7b518b3`): for a stage with no texture, the colour or alpha op that reads the
texture - through an argument it uses, or implicitly through its alpha - passes the current
value through. `MODULATE` on an empty stage 0 is unchanged (it already passed the vertex colour
through); ops that never read the texture are unchanged. Both backends share the generator, so
this applies to Windows, Linux and macOS.

**How it was pinned down**, each measured on the Rhythm frame with `XBE_CAPTURE_DIR` captures:

| Ruled out | Evidence |
| --- | --- |
| Fog | fog colour `FF51345A` (dark purple), linear 5000-15000 |
| Lights | none enabled (`light_enable 0`); lit colour is ambient × vertex colour |
| Specular | disabled on every draw; skipping the add changed nothing |
| Texture data | all 47 floor/wall textures byte-identical between guest memory and the GPU image, none white |
| Diffuse | the floor drawing its diffuse alone: orange/brown baked lighting, 0% white |
| Texture sampling | the floor drawing its texture alone: the correct tiled dance floor |
| Lost texture | textures reach the renderer only through `SetTexture`/`SwitchTexture`; `Walk` saw no texture methods |

The generated pixel shader then showed `float4 t1 = float4(1,1,1,1);` followed by
`lerp(cur.rgb, t1.rgb, t1.a)`.

**Verified:** Rhythm 0.0% pure white after the fix (53-75% before), floor and turntable
platforms textured; menus and the Collector arena unchanged over a 120 s `FUZION_AUTOSTART` run.
Whether this is also the floor seen white once on Linux is likely but not confirmed - that
arena was not identified.
