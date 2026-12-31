// Prints the graphics card's name if it can do all the drawing. Fails if there is
// none, its driver is missing, or OpenGL would run on the processor: that works, but
// is slower than programs that draw on the processor themselves.
#include <EGL/egl.h>
#include <EGL/eglext.h>
#include <GL/gl.h>
#include <fcntl.h>
#include <gbm.h>
#include <glob.h>
#include <stdio.h>
#include <string.h>

static int usable(const char *path) {
  int fd = open(path, O_RDWR | O_CLOEXEC);
  struct gbm_device *gbm = fd < 0 ? NULL : gbm_create_device(fd);
  EGLDisplay d = gbm ? eglGetPlatformDisplay(EGL_PLATFORM_GBM_KHR, gbm, NULL) : EGL_NO_DISPLAY;
  if (d == EGL_NO_DISPLAY || !eglInitialize(d, NULL, NULL) || !eglBindAPI(EGL_OPENGL_API)) return 0;
  // OpenGL 4.3 is what Ghostty needs. The compositor and WebKit need less.
  const EGLint want[] = {EGL_CONTEXT_MAJOR_VERSION, 4, EGL_CONTEXT_MINOR_VERSION, 3,
                         EGL_CONTEXT_OPENGL_PROFILE_MASK, EGL_CONTEXT_OPENGL_CORE_PROFILE_BIT, EGL_NONE};
  EGLContext c = eglCreateContext(d, EGL_NO_CONFIG_KHR, EGL_NO_CONTEXT, want);
  if (c == EGL_NO_CONTEXT || !eglMakeCurrent(d, EGL_NO_SURFACE, EGL_NO_SURFACE, c)) return 0;
  const GLubyte *(*string)(GLenum) = (void *)eglGetProcAddress("glGetString");
  const char *name = string ? (const char *)string(GL_RENDERER) : NULL;
  if (!name) return 0;
  puts(name);
  return !strstr(name, "llvmpipe") && !strstr(name, "softpipe") && !strstr(name, "swrast");
}

int main(void) {
  glob_t cards;
  if (glob("/dev/dri/card*", 0, NULL, &cards)) return 1;
  for (size_t i = 0; i < cards.gl_pathc; i++)
    if (usable(cards.gl_pathv[i])) return 0;
  return 1;
}
