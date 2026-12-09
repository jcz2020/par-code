#include <caml/mlvalues.h>
#include <sys/ioctl.h>
#include <unistd.h>

/* v0.18.11 (#49): the tty winsize as (columns << 16) | rows, or -1.
   Notty's Term.size only changes when its SIGWINCH handler runs; macOS can
   strand that signal until the next key, so the reader needs a signal-free
   check to decide whether a repaint is due. */
CAMLprim value par_tty_winsize(value unit) {
  (void)unit;
  struct winsize ws;
  if (ioctl(STDOUT_FILENO, TIOCGWINSZ, &ws) == 0 && ws.ws_col > 0 && ws.ws_row > 0)
    return Val_int(((int)ws.ws_col << 16) | (int)ws.ws_row);
  return Val_int(-1);
}
