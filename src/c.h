/* The C libraries Twikey uses, translated into the `c` module by build.zig. */
#define _GNU_SOURCE
#include <cairo.h>
#include <cairo-ft.h>
#include <sqlite3.h>
#include <math.h>
#include <linux/input.h>

/* Wayland, and the protocol headers build.zig generates. */
#include <wayland-client.h>
#include "wlr-layer-shell-unstable-v1.h"
#include "xdg-shell.h"
#include "viewporter.h"
#include "fractional-scale-v1.h"

/* System calls, through libc. */
#include <errno.h>
#include <fcntl.h>
#include <poll.h>
#include <signal.h>
#include <stdlib.h>
#include <string.h>
#include <sys/file.h>
#include <sys/inotify.h>
#include <sys/mman.h>
#include <sys/stat.h>
#include <sys/wait.h>
#include <unistd.h>
