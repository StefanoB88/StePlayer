package com.steplayer.app.player.vlc

import org.jetbrains.skia.FilterTileMode
import org.jetbrains.skia.Image
import org.jetbrains.skia.Paint
import org.jetbrains.skia.Rect
import org.jetbrains.skia.RuntimeEffect
import org.jetbrains.skia.RuntimeShaderBuilder
import org.jetbrains.skia.SamplingMode
import org.jetbrains.skia.Shader
import org.jetbrains.skia.Surface

/**
 * GPU YUV 4:2:0 (I420) → RGB conversion shader (SkSL), compiled once and reused across frames.
 *
 * Sampling the three 8-bit GRAY_8 planes directly on the GPU (Direct3D 12 on Windows, Metal on macOS) removes
 * libVLC's single-threaded CPU swscale conversion and cuts frame memory/PCIe bandwidth by 2.67× (1.5 Bpp vs 4 Bpp).
 * Clamps sampling inside [visibleW]×[visibleH] so padded decoder buffers (e.g. 1920×1088 for 1080p) never bleed.
 */
internal object YuvShader {
    private const val SKSL = """
        uniform shader yTex;
        uniform shader uTex;
        uniform shader vTex;
        uniform float4 dstRect;
        uniform float2 srcSize;
        uniform float isBt709;

        half4 main(float2 fragCoord) {
            float2 uv = (fragCoord - dstRect.xy) * dstRect.zw;
            float2 p = uv * srcSize;
            float2 pY = clamp(p, float2(0.5), srcSize - float2(0.5));
            float2 uvMax = max(srcSize * 0.5 - float2(0.5), float2(0.5));
            float2 pUV = clamp(p * 0.5, float2(0.5), uvMax);

            float y = yTex.eval(pY).r * 1.16438356 - 0.07305936;
            float u = uTex.eval(pUV).r - 0.50196078;
            float v = vTex.eval(pUV).r - 0.50196078;

            float3 rgb709 = float3(
                y + 1.79274107 * v,
                y - 0.21324861 * u - 0.53290933 * v,
                y + 2.11240179 * u
            );
            float3 rgb601 = float3(
                y + 1.59602678 * v,
                y - 0.39176229 * u - 0.81296765 * v,
                y + 2.01723214 * u
            );
            float3 rgb = clamp(mix(rgb601, rgb709, isBt709), 0.0, 1.0);
            return half4(half3(rgb), 1.0);
        }
    """

    private val effect: RuntimeEffect by lazy { RuntimeEffect.makeForShader(SKSL) }

    fun planeShader(plane: Image): Shader =
        plane.makeShader(FilterTileMode.CLAMP, FilterTileMode.CLAMP, SamplingMode.LINEAR, null)

    fun makeShader(
        yShader: Shader,
        uShader: Shader,
        vShader: Shader,
        dstLeft: Float,
        dstTop: Float,
        dstWidth: Float,
        dstHeight: Float,
        visibleWidth: Float,
        visibleHeight: Float,
    ): Shader {
        val builder = RuntimeShaderBuilder(effect)
        return try {
            builder.child("yTex", yShader)
            builder.child("uTex", uShader)
            builder.child("vTex", vShader)
            builder.uniform("dstRect", dstLeft, dstTop, 1f / dstWidth.coerceAtLeast(1f), 1f / dstHeight.coerceAtLeast(1f))
            builder.uniform("srcSize", visibleWidth.coerceAtLeast(2f), visibleHeight.coerceAtLeast(2f))
            builder.uniform("isBt709", if (visibleHeight >= 720f) 1f else 0f)
            builder.makeShader(null)
        } finally {
            builder.close()
        }
    }

    /** Renders an I420 [frame] to an RGBA raster [Image] using the exact same shader (used by snapshots/smoke tests). */
    fun renderToImage(frame: VideoFrame, visibleWidth: Int = frame.width, visibleHeight: Int = frame.height): Image {
        val w = visibleWidth.coerceIn(1, frame.width)
        val h = visibleHeight.coerceIn(1, frame.height)
        val yS = planeShader(frame.y)
        val uS = planeShader(frame.u)
        val vS = planeShader(frame.v)
        val combined = makeShader(yS, uS, vS, 0f, 0f, w.toFloat(), h.toFloat(), w.toFloat(), h.toFloat())
        val paint = Paint().apply { shader = combined }
        val surface = Surface.makeRasterN32Premul(w, h)
        return try {
            surface.canvas.drawRect(Rect.makeWH(w.toFloat(), h.toFloat()), paint)
            surface.makeImageSnapshot()
        } finally {
            paint.close()
            combined.close()
            yS.close()
            uS.close()
            vS.close()
            surface.close()
        }
    }
}
