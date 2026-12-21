package io.github.foadsf.parallax.preview

import android.graphics.Bitmap
import android.opengl.GLES30
import android.opengl.GLSurfaceView
import android.opengl.GLUtils
import android.opengl.Matrix
import java.nio.ByteBuffer
import java.nio.ByteOrder
import javax.microedition.khronos.egl.EGLConfig
import javax.microedition.khronos.opengles.GL10

class MeshRenderer(private val state: MeshSceneState) : GLSurfaceView.Renderer {

    @Volatile var surfaceReady: Boolean = false
        private set

    private var meshProgram = 0
    private var decalProgram = 0
    private var uMVP = 0; private var uModel = 0; private var uNormal = 0
    private var uLight = 0; private var uCam = 0
    private var uDMVP = 0; private var uDModel = 0; private var uDNormal = 0; private var uDLight = 0
    private var uDTex = 0; private var uDPos = 0; private var uDNormalV = 0
    private var uDTangent = 0; private var uDBitangent = 0
    private var uDSize = 0; private var uDRot = 0; private var uDOpacity = 0

    private var vbo = 0
    private var ibo = 0
    private var indexCount = 0
    private var meshUploaded = false

    override fun onSurfaceCreated(gl: GL10?, config: EGLConfig?) {
        GLES30.glClearColor(0.043f, 0.051f, 0.063f, 1f)
        GLES30.glEnable(GLES30.GL_DEPTH_TEST)
        GLES30.glDisable(GLES30.GL_CULL_FACE)

        meshProgram = compile(MESH_VS, MESH_FS)
        decalProgram = compile(DECAL_VS, DECAL_FS)

        uMVP = GLES30.glGetUniformLocation(meshProgram, "uMVP")
        uModel = GLES30.glGetUniformLocation(meshProgram, "uModel")
        uNormal = GLES30.glGetUniformLocation(meshProgram, "uNormalMatrix")
        uLight = GLES30.glGetUniformLocation(meshProgram, "uLightDir")
        uCam = GLES30.glGetUniformLocation(meshProgram, "uCameraPos")

        uDMVP = GLES30.glGetUniformLocation(decalProgram, "uMVP")
        uDModel = GLES30.glGetUniformLocation(decalProgram, "uModel")
        uDNormal = GLES30.glGetUniformLocation(decalProgram, "uNormalMatrix")
        uDLight = GLES30.glGetUniformLocation(decalProgram, "uLightDir")
        uDTex = GLES30.glGetUniformLocation(decalProgram, "uTattoo")
        uDPos = GLES30.glGetUniformLocation(decalProgram, "uDecalPos")
        uDNormalV = GLES30.glGetUniformLocation(decalProgram, "uDecalNormal")
        uDTangent = GLES30.glGetUniformLocation(decalProgram, "uDecalTangent")
        uDBitangent = GLES30.glGetUniformLocation(decalProgram, "uDecalBitangent")
        uDSize = GLES30.glGetUniformLocation(decalProgram, "uDecalSize")
        uDRot = GLES30.glGetUniformLocation(decalProgram, "uDecalRotation")
        uDOpacity = GLES30.glGetUniformLocation(decalProgram, "uDecalOpacity")

        state.decals.forEach { it.glTextureId = 0 }
        meshUploaded = false
        surfaceReady = true
    }

    override fun onSurfaceChanged(gl: GL10?, width: Int, height: Int) {
        GLES30.glViewport(0, 0, width, height)
        state.viewportWidth = width
        state.viewportHeight = height
    }

    override fun onDrawFrame(gl: GL10?) {
        GLES30.glClear(GLES30.GL_COLOR_BUFFER_BIT or GLES30.GL_DEPTH_BUFFER_BIT)
        val mesh = state.mesh ?: return
        if (!meshUploaded) uploadMesh(mesh)

        val aspect = state.viewportWidth.toFloat() / state.viewportHeight.toFloat().coerceAtLeast(1)
        val vp = state.camera.getViewProjection(aspect)
        val model = FloatArray(16).also { Matrix.setIdentityM(it, 0) }
        val mvp = FloatArray(16).also { Matrix.multiplyMM(it, 0, vp, 0, model, 0) }
        val nrm = FloatArray(16).also {
            Matrix.invertM(it, 0, model, 0)
            Matrix.transposeM(it, 0, it, 0)
        }
        val eye = state.camera.eye()
        val lightDir = floatArrayOf(0.4f, 0.9f, 0.5f)

        GLES30.glDisable(GLES30.GL_BLEND)
        GLES30.glUseProgram(meshProgram)
        GLES30.glUniformMatrix4fv(uMVP, 1, false, mvp, 0)
        GLES30.glUniformMatrix4fv(uModel, 1, false, model, 0)
        GLES30.glUniformMatrix4fv(uNormal, 1, false, nrm, 0)
        GLES30.glUniform3f(uLight, lightDir[0], lightDir[1], lightDir[2])
        GLES30.glUniform3f(uCam, eye[0], eye[1], eye[2])
        bindMesh()
        GLES30.glDrawElements(GLES30.GL_TRIANGLES, indexCount, GLES30.GL_UNSIGNED_INT, 0)

        for (decal in state.decals) {
            if (!decal.visible || decal.opacity <= 0.01f) continue
            drawDecal(decal, mvp, model, nrm, lightDir)
        }
    }

    private fun drawDecal(decal: TattooDecal, mvp: FloatArray, model: FloatArray,
                          nrm: FloatArray, lightDir: FloatArray) {
        if (decal.glTextureId == 0) {
            val bmp = decal.bitmap ?: return
            decal.glTextureId = uploadTexture(bmp)
        }
        GLES30.glEnable(GLES30.GL_BLEND)
        GLES30.glBlendFunc(GLES30.GL_SRC_ALPHA, GLES30.GL_ONE_MINUS_SRC_ALPHA)
        GLES30.glDepthFunc(GLES30.GL_LEQUAL)
        GLES30.glDepthMask(false)
        GLES30.glEnable(GLES30.GL_POLYGON_OFFSET_FILL)
        GLES30.glPolygonOffset(-1.5f, -1.5f)

        GLES30.glUseProgram(decalProgram)
        GLES30.glUniformMatrix4fv(uDMVP, 1, false, mvp, 0)
        GLES30.glUniformMatrix4fv(uDModel, 1, false, model, 0)
        GLES30.glUniformMatrix4fv(uDNormal, 1, false, nrm, 0)
        GLES30.glUniform3f(uDLight, lightDir[0], lightDir[1], lightDir[2])

        GLES30.glActiveTexture(GLES30.GL_TEXTURE0)
        GLES30.glBindTexture(GLES30.GL_TEXTURE_2D, decal.glTextureId)
        GLES30.glUniform1i(uDTex, 0)
        GLES30.glUniform3f(uDPos, decal.position[0], decal.position[1], decal.position[2])
        GLES30.glUniform3f(uDNormalV, decal.normal[0], decal.normal[1], decal.normal[2])
        GLES30.glUniform3f(uDTangent, decal.tangent[0], decal.tangent[1], decal.tangent[2])
        GLES30.glUniform3f(uDBitangent, decal.bitangent[0], decal.bitangent[1], decal.bitangent[2])
        GLES30.glUniform1f(uDSize, decal.size * decal.scaleMultiplier)
        GLES30.glUniform1f(uDRot, decal.rotation)
        GLES30.glUniform1f(uDOpacity, decal.opacity)

        bindMesh()
        GLES30.glDrawElements(GLES30.GL_TRIANGLES, indexCount, GLES30.GL_UNSIGNED_INT, 0)

        GLES30.glDisable(GLES30.GL_POLYGON_OFFSET_FILL)
        GLES30.glDepthMask(true)
        GLES30.glDepthFunc(GLES30.GL_LESS)
        GLES30.glDisable(GLES30.GL_BLEND)
    }

    private fun uploadTexture(bitmap: Bitmap): Int {
        val ids = IntArray(1)
        GLES30.glGenTextures(1, ids, 0)
        GLES30.glBindTexture(GLES30.GL_TEXTURE_2D, ids[0])
        GLES30.glTexParameteri(GLES30.GL_TEXTURE_2D, GLES30.GL_TEXTURE_MIN_FILTER, GLES30.GL_LINEAR)
        GLES30.glTexParameteri(GLES30.GL_TEXTURE_2D, GLES30.GL_TEXTURE_MAG_FILTER, GLES30.GL_LINEAR)
        GLES30.glTexParameteri(GLES30.GL_TEXTURE_2D, GLES30.GL_TEXTURE_WRAP_S, GLES30.GL_CLAMP_TO_EDGE)
        GLES30.glTexParameteri(GLES30.GL_TEXTURE_2D, GLES30.GL_TEXTURE_WRAP_T, GLES30.GL_CLAMP_TO_EDGE)
        GLUtils.texImage2D(GLES30.GL_TEXTURE_2D, 0, bitmap, 0)
        return ids[0]
    }

    private fun uploadMesh(mesh: MeshData) {
        val bufs = IntArray(2)
        GLES30.glGenBuffers(2, bufs, 0)
        vbo = bufs[0]; ibo = bufs[1]

        mesh.vertexData.rewind()
        GLES30.glBindBuffer(GLES30.GL_ARRAY_BUFFER, vbo)
        GLES30.glBufferData(GLES30.GL_ARRAY_BUFFER, mesh.vertexCount * 40, mesh.vertexData, GLES30.GL_STATIC_DRAW)

        GLES30.glBindBuffer(GLES30.GL_ELEMENT_ARRAY_BUFFER, ibo)
        GLES30.glBufferData(GLES30.GL_ELEMENT_ARRAY_BUFFER, mesh.indices.size * 4, mesh.indexBuffer(), GLES30.GL_STATIC_DRAW)

        indexCount = mesh.indices.size
        meshUploaded = true
    }

    private fun bindMesh() {
        GLES30.glBindBuffer(GLES30.GL_ARRAY_BUFFER, vbo)
        GLES30.glBindBuffer(GLES30.GL_ELEMENT_ARRAY_BUFFER, ibo)
        GLES30.glEnableVertexAttribArray(0)
        GLES30.glVertexAttribPointer(0, 3, GLES30.GL_FLOAT, false, 40, 0)
        GLES30.glEnableVertexAttribArray(1)
        GLES30.glVertexAttribPointer(1, 3, GLES30.GL_FLOAT, false, 40, 12)
        GLES30.glEnableVertexAttribArray(2)
        GLES30.glVertexAttribPointer(2, 3, GLES30.GL_FLOAT, false, 40, 24)
    }

    fun renderToBitmap(outW: Int, outH: Int): Bitmap {
        val fb = IntArray(1); val tex = IntArray(1)
        GLES30.glGenFramebuffers(1, fb, 0)
        GLES30.glGenTextures(1, tex, 0)
        GLES30.glBindTexture(GLES30.GL_TEXTURE_2D, tex[0])
        GLES30.glTexImage2D(GLES30.GL_TEXTURE_2D, 0, GLES30.GL_RGBA,
            outW, outH, 0, GLES30.GL_RGBA, GLES30.GL_UNSIGNED_BYTE, null)
        GLES30.glTexParameteri(GLES30.GL_TEXTURE_2D, GLES30.GL_TEXTURE_MIN_FILTER, GLES30.GL_LINEAR)
        GLES30.glTexParameteri(GLES30.GL_TEXTURE_2D, GLES30.GL_TEXTURE_MAG_FILTER, GLES30.GL_LINEAR)

        GLES30.glBindFramebuffer(GLES30.GL_FRAMEBUFFER, fb[0])
        GLES30.glFramebufferTexture2D(GLES30.GL_FRAMEBUFFER,
            GLES30.GL_COLOR_ATTACHMENT0, GLES30.GL_TEXTURE_2D, tex[0], 0)
        val st = GLES30.glCheckFramebufferStatus(GLES30.GL_FRAMEBUFFER)
        if (st != GLES30.GL_FRAMEBUFFER_COMPLETE) {
            GLES30.glBindFramebuffer(GLES30.GL_FRAMEBUFFER, 0)
            GLES30.glDeleteFramebuffers(1, fb, 0)
            GLES30.glDeleteTextures(1, tex, 0)
            throw RuntimeException("FBO incomplete: 0x${st.toString(16)}")
        }

        val oldW = state.viewportWidth; val oldH = state.viewportHeight
        onSurfaceChanged(null, outW, outH)
        onDrawFrame(null)
        GLES30.glFinish()

        val buf = ByteBuffer.allocateDirect(outW * outH * 4).order(ByteOrder.nativeOrder())
        GLES30.glReadPixels(0, 0, outW, outH, GLES30.GL_RGBA, GLES30.GL_UNSIGNED_BYTE, buf)
        buf.rewind()

        val pixels = IntArray(outW * outH)
        val bufInts = buf.order(ByteOrder.nativeOrder()).asIntBuffer()
        val row = IntArray(outW)
        for (y in 0 until outH) {
            val srcRow = outH - 1 - y
            bufInts.position(srcRow * outW)
            bufInts.get(row)
            val base = y * outW
            for (x in 0 until outW) {
                val rgba = row[x]
                val r = rgba and 0xFF
                val g = (rgba shr 8) and 0xFF
                val b = (rgba shr 16) and 0xFF
                val a = (rgba shr 24) and 0xFF
                pixels[base + x] = (a shl 24) or (r shl 16) or (g shl 8) or b
            }
        }
        val out = Bitmap.createBitmap(pixels, outW, outH, Bitmap.Config.ARGB_8888)

        GLES30.glBindFramebuffer(GLES30.GL_FRAMEBUFFER, 0)
        GLES30.glDeleteFramebuffers(1, fb, 0)
        GLES30.glDeleteTextures(1, tex, 0)
        onSurfaceChanged(null, oldW, oldH)
        return out
    }

    private fun compile(vs: String, fs: String): Int {
        val v = compileShader(GLES30.GL_VERTEX_SHADER, vs)
        val f = compileShader(GLES30.GL_FRAGMENT_SHADER, fs)
        val prog = GLES30.glCreateProgram()
        GLES30.glAttachShader(prog, v)
        GLES30.glAttachShader(prog, f)
        GLES30.glLinkProgram(prog)
        val st = IntArray(1)
        GLES30.glGetProgramiv(prog, GLES30.GL_LINK_STATUS, st, 0)
        if (st[0] == 0) {
            val log = GLES30.glGetProgramInfoLog(prog) ?: "(no log)"
            GLES30.glDeleteProgram(prog)
            GLES30.glDeleteShader(v)
            GLES30.glDeleteShader(f)
            throw RuntimeException("Program link failed: $log")
        }
        GLES30.glDeleteShader(v)
        GLES30.glDeleteShader(f)
        return prog
    }

    private fun compileShader(type: Int, src: String): Int {
        val s = GLES30.glCreateShader(type)
        GLES30.glShaderSource(s, src)
        GLES30.glCompileShader(s)
        val st = IntArray(1)
        GLES30.glGetShaderiv(s, GLES30.GL_COMPILE_STATUS, st, 0)
        if (st[0] == 0) {
            val log = GLES30.glGetShaderInfoLog(s) ?: "(no log)"
            GLES30.glDeleteShader(s)
            throw RuntimeException("Shader compile failed: $log")
        }
        return s
    }

    companion object {
        private const val MESH_VS = """#version 300 es
            layout(location=0) in vec3 aPos;
            layout(location=1) in vec3 aNormal;
            layout(location=2) in vec3 aColor;
            uniform mat4 uMVP;
            uniform mat4 uModel;
            uniform mat4 uNormalMatrix;
            out vec3 vWorldPos;
            out vec3 vNormal;
            out vec3 vColor;
            void main() {
                vWorldPos = (uModel * vec4(aPos, 1.0)).xyz;
                vNormal = normalize((uNormalMatrix * vec4(aNormal, 0.0)).xyz);
                vColor = aColor;
                gl_Position = uMVP * vec4(aPos, 1.0);
            }"""

        private const val MESH_FS = """#version 300 es
            precision highp float;
            in vec3 vWorldPos;
            in vec3 vNormal;
            in vec3 vColor;
            uniform vec3 uLightDir;
            uniform vec3 uCameraPos;
            out vec4 fragColor;
            void main() {
                vec3 N = normalize(vNormal);
                vec3 L = normalize(uLightDir);
                float diff = abs(dot(N, L));
                vec3 V = normalize(uCameraPos - vWorldPos);
                vec3 H = normalize(L + V);
                float spec = pow(abs(dot(N, H)), 32.0);
                vec3 color = vColor * (0.35 + 0.65 * diff) + vec3(0.06) * spec;
                fragColor = vec4(color, 1.0);
            }"""

        private const val DECAL_VS = """#version 300 es
            layout(location=0) in vec3 aPos;
            layout(location=1) in vec3 aNormal;
            layout(location=2) in vec3 aColor;
            uniform mat4 uMVP;
            uniform mat4 uModel;
            uniform mat4 uNormalMatrix;
            out vec3 vWorldPos;
            out vec3 vNormal;
            void main() {
                vWorldPos = (uModel * vec4(aPos, 1.0)).xyz;
                vNormal = normalize((uNormalMatrix * vec4(aNormal, 0.0)).xyz);
                gl_Position = uMVP * vec4(aPos, 1.0);
            }"""

        private const val DECAL_FS = """#version 300 es
            precision highp float;
            in vec3 vWorldPos;
            in vec3 vNormal;
            uniform vec3 uLightDir;
            uniform sampler2D uTattoo;
            uniform vec3 uDecalPos;
            uniform vec3 uDecalNormal;
            uniform vec3 uDecalTangent;
            uniform vec3 uDecalBitangent;
            uniform float uDecalSize;
            uniform float uDecalRotation;
            uniform float uDecalOpacity;
            out vec4 fragColor;
            void main() {
                vec3 d = vWorldPos - uDecalPos;
                float sideDist = abs(dot(d, uDecalNormal));
                if (sideDist > uDecalSize * 0.6) discard;
                vec2 local = vec2(dot(d, uDecalTangent), dot(d, uDecalBitangent));
                float c = cos(uDecalRotation);
                float s = sin(uDecalRotation);
                vec2 rot = vec2(c * local.x - s * local.y, s * local.x + c * local.y);
                vec2 uv = rot / (2.0 * uDecalSize) + 0.5;
                if (uv.x < 0.0 || uv.x > 1.0 || uv.y < 0.0 || uv.y > 1.0) discard;
                vec4 t = texture(uTattoo, uv);
                if (t.a < 0.02) discard;
                vec3 N = normalize(vNormal);
                vec3 L = normalize(uLightDir);
                float diff = abs(dot(N, L));
                vec3 lit = t.rgb * (0.45 + 0.55 * diff);
                fragColor = vec4(lit, t.a * uDecalOpacity);
            }"""
    }
}
