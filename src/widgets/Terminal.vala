/* Terminal.vala
 *
 * Copyright 2020-2022 Paulo Queiroz <pvaqueiroz@gmail.com>
 *
 * This program is free software: you can redistribute it and/or modify
 * it under the terms of the GNU General Public License as published by
 * the Free Software Foundation, either version 3 of the License, or
 * (at your option) any later version.
 *
 * This program is distributed in the hope that it will be useful,
 * but WITHOUT ANY WARRANTY; without even the implied warranty of
 * MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
 * GNU General Public License for more details.
 *
 * You should have received a copy of the GNU General Public License
 * along with this program.  If not, see <http://www.gnu.org/licenses/>.
 *
 * SPDX-License-Identifier: GPL-3.0-or-later
 */

public class Terminal.Terminal : Vte.Terminal {
  /**
   * List of available drop targets for Terminal
   */
  private enum DropTargets {
    URILIST,
    STRING,
    TEXT,
  }

  static string[] blackbox_envv = {
    "TERM=xterm-256color",
    "COLORTERM=truecolor",
    "TERM_PROGRAM=%s".printf(APP_NAME),
    "BLANKBOX_THEMES_DIR=%s".printf(Constants.get_user_schemes_dir()),
    "BLACKBOX_THEMES_DIR=%s".printf(Constants.get_user_schemes_dir()),
    "VTE_VERSION=%u".printf(
      Vte.MAJOR_VERSION * 10000 + Vte.MINOR_VERSION * 100 + Vte.MICRO_VERSION
    )
  };

  // Signals

  /**
   * This signal is emitted when the terminal process exits. Something should
   * listen for this signal and close the tab that contains this terminal.
   */
  public signal void exit();

  public signal void spawn_failed(string? error_message);

  public signal void context_changed(ProcessContext context);

  // Properties

  public Scheme   scheme  { get; set; }
  public Pid      pid     { get; protected set; default = -1; }
  public Process? process { get; protected set; default = null; }
  public uint     id      { get; private set; }

  public bool needs_attention {
    get;
    protected set;
    default = false;
  }

  public uint user_scrollback_lines {
    get {
      var settings = Settings.get_default();

      switch (settings.scrollback_mode) {
        case ScrollbackMode.FIXED:     return settings.scrollback_lines;
        case ScrollbackMode.UNLIMITED: return -1;
        case ScrollbackMode.DISABLED:  return 0;
        default:
          error("Invalid scrollback-mode %u", settings.scrollback_mode);
      }
    }
  }

  // Fields

  public Window window;
  private uint  original_scrollback_lines;
  private static uint next_id = 0;
  private uint attention_timer = 0;
  private CursorTrail cursor_trail = new CursorTrail();
  private uint cursor_trail_tick = 0;
  private bool cursor_motion_pending = false;
  private Gtk.EmojiChooser? emoji_chooser = null;
  internal bool cursor_trail_animating { get { return this.cursor_trail_tick != 0; } }

  // FIXME: either get rid of this field, or stop creating a local copy of
  // settings every time we need to use it
  private Settings settings;

  public Terminal (Window window, string? command = null, string? cwd = null) {
    Object(
      allow_hyperlink: true,
      receives_default: true,
      scroll_unit_is_pixels: true
    );
    this.id = next_id;
    next_id++;

    this.original_scrollback_lines = this.scrollback_lines;

    this.window = window;

    this.hexpand = true;
    this.vexpand = true;
    this.halign = Gtk.Align.FILL;
    this.valign = Gtk.Align.FILL;

    this.child_exited.connect(this.on_child_exited);

    this.settings = Settings.get_default();
    ThemeProvider.get_default().notify["current-theme"].connect(
      this.on_theme_changed);
    this.settings.notify["font"].connect(this.on_font_changed);
    this.settings.notify["terminal-padding"].connect(this.on_padding_changed);
    this.settings.notify["opacity"].connect(this.on_theme_changed);
    this.settings.notify["cursor-use-accent"].connect(this.on_cursor_color_changed);
    Adw.StyleManager.get_default().notify["accent-color"].connect(this.on_cursor_color_changed);

    this.setup_drag_drop();
    this.setup_regexes();
    this.connect_signals();
    this.bind_data();
    this.on_theme_changed();
    this.on_font_changed();
    this.on_padding_changed();

    try {
      this.spawn(command, cwd);
    } catch (Error e) {
      string error_message = e.message;
      Idle.add_once(() => this.spawn_failed(error_message));
    }
  }

#if BLACKBOX_DEBUG_MEMORY
  ~Terminal () {
    message("Terminal destroyed");
  }

#endif

  public override void dispose() {
    this.stop_cursor_trail();
    if (this.emoji_chooser != null) {
      this.emoji_chooser.unparent();
      this.emoji_chooser = null;
    }
#if BLACKBOX_DEBUG_MEMORY
    message("Terminal dispose");
#endif
    base.dispose();
  }

  // Methods ===================================================================

  internal Gdk.Rectangle get_emoji_anchor() {
    long column, row;
    this.get_cursor_position(out column, out row);
    int width = (int) this.get_char_width();
    int height = (int) this.get_char_height();
    double scroll = this.vadjustment.value;
    if (!this.scroll_unit_is_pixels) scroll *= height;
    // Popovers, like snapshots, use the content box; CSS padding is already applied.
    return Gdk.Rectangle() {
      x = (int) column * width,
      y = (int) Math.floor(row * height - scroll),
      width = width,
      height = height,
    };
  }

  private void position_emoji_picker() {
    if (this.emoji_chooser == null) return;
    var anchor = this.get_emoji_anchor();
    var root = this.get_root() as Gtk.Widget;
    var point = Graphene.Point().init(anchor.x, anchor.y + anchor.height / 2);
    var in_root = Graphene.Point();
    bool above = root != null && this.compute_point(root, point, out in_root)
                 && in_root.y > root.get_height() / 2;
    this.emoji_chooser.position = above ? Gtk.PositionType.TOP : Gtk.PositionType.BOTTOM;
    this.emoji_chooser.set_pointing_to(anchor);
  }

  public void show_emoji_picker() {
    if (!this.get_mapped() || !this.input_enabled || this.get_char_height() <= 0) return;
    this.vadjustment.value = double.max(this.vadjustment.lower,
      this.vadjustment.upper - this.vadjustment.page_size);
    if (this.emoji_chooser == null) {
      this.emoji_chooser = new Gtk.EmojiChooser();
      this.emoji_chooser.set_parent(this);
      this.emoji_chooser.emoji_picked.connect((emoji) => {
        this.emoji_chooser.popdown();
        this.grab_focus();
        this.paste_text(emoji);
      });
      this.emoji_chooser.closed.connect(() => {
        if (this.get_mapped()) this.grab_focus();
      });
    }
    this.position_emoji_picker();
    this.emoji_chooser.popup();
  }

  public override void size_allocate(int width, int height, int baseline) {
    base.size_allocate(width, height, baseline);
    if (this.emoji_chooser != null && this.emoji_chooser.visible) {
      this.position_emoji_picker();
      this.emoji_chooser.present();
    }
  }

  private void cancel_cursor_trail_animation() {
    if (this.cursor_trail_tick != 0) {
      this.remove_tick_callback(this.cursor_trail_tick);
      this.cursor_trail_tick = 0;
    }
    this.cursor_trail.cancel();
  }

  private void stop_cursor_trail() {
    this.cancel_cursor_trail_animation();
    this.cursor_trail.reset();
    this.cursor_motion_pending = false;
  }

  internal void cursor_trail_key(uint keyval, Gdk.ModifierType state) {
    switch (keyval) {
      case Gdk.Key.Left: case Gdk.Key.Right:
      case Gdk.Key.Up: case Gdk.Key.Down:
      case Gdk.Key.Home: case Gdk.Key.End:
      case Gdk.Key.KP_Left: case Gdk.Key.KP_Right:
      case Gdk.Key.KP_Up: case Gdk.Key.KP_Down:
      case Gdk.Key.KP_Home: case Gdk.Key.KP_End:
      case Gdk.Key.BackSpace: case Gdk.Key.Delete:
        this.cursor_motion_pending = true;
        return;
    }
    bool control_motion = (state & Gdk.ModifierType.CONTROL_MASK) != 0 &&
      keyval in new uint[] { Gdk.Key.a, Gdk.Key.e, Gdk.Key.b, Gdk.Key.f,
                            Gdk.Key.h, Gdk.Key.w, Gdk.Key.u, Gdk.Key.p, Gdk.Key.n };
    bool alt_motion = (state & Gdk.ModifierType.ALT_MASK) != 0 &&
      keyval in new uint[] { Gdk.Key.b, Gdk.Key.f };
    this.cursor_motion_pending = control_motion || alt_motion;
    if (!this.cursor_motion_pending) {
      this.cancel_cursor_trail_animation();
      this.queue_draw();
    }
  }

  // The shipped Vala binding incorrectly copies this output argument.
  [CCode(cname = "blackbox_accessible_text_get_extents", cheader_filename = "utils/cursor-geometry.h")]
  private static extern bool get_text_extents(Gtk.AccessibleText text,
    uint start, uint end, out Graphene.Rect bounds);

  internal bool get_cursor_bounds(out Graphene.Rect bounds) {
    bounds = Graphene.Rect();
    if (!this.enable_a11y || this.get_char_width() <= 0) return false;
    var adjustment = this.vadjustment;
    if (adjustment.value < adjustment.upper - adjustment.page_size - 1) return false;
    var text = (Gtk.AccessibleText) this;
    uint caret = text.get_caret_position();
    if (!get_text_extents(text, caret, caret, out bounds)) return false;
    long column;
    this.get_cursor_position(out column, null);
    // GTK4 has already applied CSS padding to the snapshot coordinate space.
    bounds.origin.x = column * this.get_char_width();
    bounds.size.width = this.get_char_width();
    bounds.size.height = this.get_char_height();
    double aspect;
    Gtk.Settings.get_default().get("gtk-cursor-aspect-ratio", out aspect);
    float glyph_height = (float) Math.round(bounds.size.height / this.cell_height_scale);
    float thickness = float.max(1, (float) Math.round(glyph_height * aspect));
    float padding_y = (bounds.size.height - glyph_height) / 2;
    switch (this.get_cursor_shape()) {
      case Vte.CursorShape.IBEAM:
        bounds.origin.y += padding_y;
        bounds.size.width = float.min(bounds.size.width, thickness);
        bounds.size.height = glyph_height;
        break;
      case Vte.CursorShape.UNDERLINE:
        bounds.origin.y += bounds.size.height - padding_y - thickness;
        bounds.size.height = float.min(glyph_height, thickness);
        break;
    }
    return bounds.origin.y >= 0 && bounds.origin.y < this.get_height();
  }

  public override void snapshot(Gtk.Snapshot snapshot) {
    base.snapshot(snapshot);
    Graphene.Rect bounds = Graphene.Rect();
    if (!this.has_focus || !this.settings.cursor_trail ||
        !Gtk.Settings.get_default().gtk_enable_animations ||
        !this.get_cursor_bounds(out bounds)) {
      this.stop_cursor_trail();
      return;
    }

    int64 now = get_monotonic_time();
    bool changed = !this.cursor_trail.target.equal(bounds);
    if (changed && !this.cursor_motion_pending) this.cancel_cursor_trail_animation();
    bool animate = this.cursor_trail.move(bounds, now, this.get_char_width(),
                                         this.get_char_height(), this.cursor_motion_pending);
    if (changed) this.cursor_motion_pending = false;
    if (animate && this.cursor_trail_tick == 0) {
      this.cursor_trail_tick = this.add_tick_callback((widget, clock) => {
        bool active = this.cursor_trail.active(clock.get_frame_time());
        this.queue_draw();
        if (!active) this.cursor_trail_tick = 0;
        return active;
      });
    }
    if (!this.cursor_trail.active(now)) return;

    var tail = this.cursor_trail.tail(now);
    var head = bounds.get_center();
    float dx = head.x - tail.x;
    float dy = head.y - tail.y;
    float distance = (float) Math.sqrt(dx * dx + dy * dy);
    if (distance < 0.5f) return;
    float nx = -dy / distance;
    float ny = dx / distance;
    float radius = (nx.abs() * bounds.size.width + ny.abs() * bounds.size.height) / 2;
    var path = new Gsk.PathBuilder();
    path.move_to(tail.x + nx * radius * 0.15f, tail.y + ny * radius * 0.15f);
    path.line_to(head.x + nx * radius, head.y + ny * radius);
    path.line_to(head.x - nx * radius, head.y - ny * radius);
    path.line_to(tail.x - nx * radius * 0.15f, tail.y - ny * radius * 0.15f);
    path.close();
    var color = this.get_cursor_color();
    color.alpha = (float) (0.55 * (1 - this.cursor_trail.progress(now)));
    snapshot.push_clip(Graphene.Rect().init(0, 0, this.get_width(), this.get_height()));
    snapshot.append_fill(path.to_path(), Gsk.FillRule.WINDING, color);
    snapshot.pop();
  }

  private void setup_drag_drop() {
    var target = new Gtk.DropTarget(Type.INVALID, Gdk.DragAction.COPY);

    target.set_gtypes({
      typeof (Gdk.FileList),
      typeof (GLib.File),
      typeof (string),
    });

    target.drop.connect(this.on_drag_data_received);

    this.add_controller(target);
  }

  private bool on_drag_data_received(
    Gtk.DropTarget target,
    Value value,
    double x,
    double y
  ) {
    var vtype = value.type();

    if (vtype == typeof (Gdk.FileList)) {
      var list = (Gdk.FileList) value.get_boxed();

      foreach (unowned GLib.File file in list.get_files()) {
        this.feed_child(Shell.quote(file.get_path()).data);
        this.feed_child(" ".data);
      }

      return true;
    } else if (vtype == typeof (GLib.File)) {
      var file = (GLib.File) value.get_object();
      var path = file?.get_path();

      if (path != null) {
        this.feed_child(Shell.quote(path).data);
        this.feed_child(" ".data);
      }

      return true;
    } else if (vtype == typeof (string)) {
      var text = value.get_string();

      if (text != null) {
        this.feed_child(text.data);
      }

      return true;
    }

    warning("You dropped something Terminal can't handle yet :(");
    return false;
  }

  private void setup_regexes() {
    foreach (unowned string str in Constants.URL_REGEX_STRINGS) {
      try {
        var reg = new Vte.Regex.for_match(
          str, -1, PCRE2.Flags.MULTILINE
        );
        int id = this.match_add_regex(reg, 0);
        this.match_set_cursor_name(id, "pointer");
      } catch (Error e) {
        warning(e.message);
      }
    }
  }

  private void on_font_changed() {
    this.font_desc = Pango.FontDescription.from_string(
      this.settings.font
    );
  }

  private Gdk.RGBA get_background_color(Scheme theme) {
    var bg_transparent = theme.background_color.copy();
    bg_transparent.alpha = this.settings.opacity * 0.01f;
    return bg_transparent;
  }

  internal Gdk.RGBA get_cursor_color() {
    if (this.settings.cursor_use_accent) {
      return Adw.StyleManager.get_default().get_accent_color_rgba();
    }
    return Gdk.RGBA() { red = 1, green = 1, blue = 1, alpha = 1 };
  }

  private void on_cursor_color_changed() {
    this.set_color_cursor(this.get_cursor_color());
    float foreground = this.settings.cursor_use_accent ? 1 : 0;
    this.set_color_cursor_foreground(Gdk.RGBA() {
      red = foreground, green = foreground, blue = foreground, alpha = 1,
    });
    this.queue_draw();
  }

  private void on_theme_changed() {
    var theme_provider = ThemeProvider.get_default();
    var theme_name = theme_provider.current_theme;
    var theme = theme_provider.themes.get(theme_name);

    if (theme == null) {
      warning("INVALID THEME '%s'", theme_name);
      return;
    }

    var bg = this.get_background_color(theme);
    this.set_colors(
      theme.foreground_color,
      bg,
      theme.palette.data
    );
    this.on_cursor_color_changed();
  }

  private Gtk.CssProvider? padding_provider = null;
  private void on_padding_changed() {
    var pad = this.settings.get_padding();

    if (this.padding_provider != null) {
      this.get_style_context().remove_provider(this.padding_provider);
      this.padding_provider = null;
    }

    this.padding_provider = get_css_provider_for_data(
      "vte-terminal { padding: %upx %upx %upx %upx; }".printf(
        pad.top,
        pad.right,
        pad.bottom,
        pad.left
      )
    );

    this.get_style_context().add_provider(
      this.padding_provider,
      Gtk.STYLE_PROVIDER_PRIORITY_APPLICATION
    );
  }

  private void bind_data() {
    this.settings.schema.bind(
      "theme-bold-is-bright",
      this,
      "bold-is-bright",
      SettingsBindFlags.DEFAULT
    );

    this.settings.schema.bind(
      "terminal-hide-cursor-while-typing",
      this,
      "pointer-autohide",
      SettingsBindFlags.DEFAULT
    );

    this.settings.schema.bind(
      "terminal-bell",
      this,
      "audible-bell",
      SettingsBindFlags.DEFAULT
    );

    this.settings.schema.bind(
      "terminal-cell-width",
      this,
      "cell-width-scale",
      SettingsBindFlags.DEFAULT
    );

    this.settings.schema.bind(
      "terminal-cell-height",
      this,
      "cell-height-scale",
      SettingsBindFlags.DEFAULT
    );

    this.settings.bind_property(
      "cursor-shape",
      this,
      "cursor-shape",
      BindingFlags.SYNC_CREATE,
      null,
      null
    );

    this.settings.bind_property(
      "cursor-blink-mode",
      this,
      "cursor-blink-mode",
      BindingFlags.SYNC_CREATE,
      null,
      null
    );

    this.bind_property(
      "user-scrollback-lines",
      this,
      "scrollback-lines",
      BindingFlags.SYNC_CREATE,
      null,
      null
    );

    // Fallback scrolling makes it so that VTE handles scrolling on its own. We
    // want VTE to let GtkScrolledWindow take care of scrolling if the user
    // enabled "show scrollbars". Thus we set
    // `enable-fallback-scrolling = !show-scrollbars`
    //
    // See:
    // - https://gitlab.gnome.org/raggesilver/blackbox/-/issues/179
    // - https://gitlab.gnome.org/GNOME/vte/-/issues/336
    this.settings.bind_property(
      "show-scrollbars",
      this,
      "enable-fallback-scrolling",
      BindingFlags.SYNC_CREATE | BindingFlags.INVERT_BOOLEAN,
      null,
      null
    );
  }

  private string process_completed_notification_id() {
    return "process-completed-%u-%u".printf(window.id, this.id);
  }

  private void on_attention_received() {
    this.needs_attention = false;
    this.withdraw_command_completed_notification();
  }

  private void connect_signals() {
    this.unmap.connect(this.stop_cursor_trail);
    this.unmap.connect(() => this.emoji_chooser?.popdown());
    this.cursor_moved.connect(() => {
      if (this.emoji_chooser != null && this.emoji_chooser.visible) this.position_emoji_picker();
    });
    this.vadjustment.value_changed.connect(() => {
      if (this.emoji_chooser != null && this.emoji_chooser.visible) this.position_emoji_picker();
    });
    this.char_size_changed.connect(this.stop_cursor_trail);
    this.notify["cursor-shape"].connect(() => {
      this.stop_cursor_trail();
      this.queue_draw();
    });
    this.vadjustment.value_changed.connect(this.stop_cursor_trail);
    this.settings.notify["cursor-trail"].connect(() => {
      this.stop_cursor_trail();
      this.queue_draw();
    });
    var kpcontroller = new Gtk.EventControllerKey() {
      name = "terminal-input",
      propagation_phase = Gtk.PropagationPhase.CAPTURE,
    };
    kpcontroller.key_pressed.connect(this.on_key_pressed);
    this.add_controller(kpcontroller);

    var left_click_controller = new Gtk.GestureClick() {
      button = Gdk.BUTTON_PRIMARY,
    };
    left_click_controller.pressed.connect((gesture, n_clicked, x, y) => {
      this.cursor_motion_pending = true;
      var event = gesture.get_current_event();
      var pattern = this.check_match_at(x, y, null) ?? this.hyperlink_hover_uri;

      if (
        (event.get_modifier_state() & Gdk.ModifierType.CONTROL_MASK) == 0 ||
        pattern == null
      ) {
        return;
      }

      try {
        GLib.AppInfo.launch_default_for_uri(pattern, null);
      } catch (Error e) {
        warning("Failed to open link %s", e.message);
      }
    });
    this.add_controller(left_click_controller);

    this.settings.notify["scrollback-lines"]
    .connect(() => {
      this.notify_property("user-scrollback-lines");
    });

    this.settings.notify["scrollback-mode"]
    .connect(() => {
      this.notify_property("user-scrollback-lines");
    });

    this.notify["has-focus"].connect(() => {
      if (this.attention_timer > 0) {
        GLib.Source.remove(this.attention_timer);
        this.attention_timer = 0;
      }
      if (this.has_focus) {
        this.attention_timer = GLib.Timeout.add_once(2 * 1000, () => {
          this.on_attention_received();
          this.attention_timer = 0;
        });
      }
    });
  }

  private void spawn(string? command, string? cwd) throws Error {
    Array<string> argv = new Array<string> ();
    Array<string> envv = new Array<string> ();
    Vte.PtyFlags flags = Vte.PtyFlags.DEFAULT;

    var settings = Settings.get_default();
    string[]? custom_shell_commandv = null;

    string shell;

    if (
      settings.use_custom_command &&
      settings.custom_shell_command != ""
    ) {
      Shell.parse_argv(settings.custom_shell_command,
                       out custom_shell_commandv);
    }

    var tmp_envv = Environ.get();

    foreach (string env in tmp_envv) {
      envv.append_val(env);
    }

    foreach (unowned string env in Terminal.blackbox_envv) {
      envv.append_val(env);
    }

    shell = Environ.get_variable(envv.data, "SHELL");
    if (shell == null || shell == "") {
      shell = Vte.get_user_shell() ?? "/bin/sh";
    }

    if (custom_shell_commandv != null) {
      foreach (unowned string s in custom_shell_commandv) {
        argv.append_val(s);
      }
    } else {
      argv.append_val(shell);
      if (settings.command_as_login_shell && command == null) {
        argv.append_val("--login");
      }
    }
    if (command != null) {
      argv.append_val("-c");
      argv.append_val(command);
    }

    this.spawn_async(
      flags,
      cwd,
      argv.data,
      envv.data,
      0,
      null,
      -1,
      null,
      this._on_spawn_finished
    );
  }

  private void _on_spawn_finished(Vte.Terminal t, Pid pid, GLib.Error? error) {
    if (error == null) {
      this.pid = pid;
      this.on_spawn_finished();
    } else {
      this.spawn_failed(error.message);
    }
  }

  private void on_spawn_finished() {
    if (_pid < 0) {
      return;
    }

    this.process = new Process() {
      terminal_fd = this.pty.get_fd(),
      pid = this.pid,
      foreground_pid = -1,
    };

    this.process.foreground_task_finished.connect((_process) => {
      if (!this.has_focus && _process.last_foreground_task_command != null) {
        this.needs_attention = true;
        this.send_command_completed_notification();
      }
    });

    this.process.notify["context"].connect((__process, spec) => {
      var context = (_process as Process)?.context ?? ProcessContext.DEFAULT;

      this.context_changed.emit(context);
      //  string context_str =
      //    context == ProcessContext.SSH
      //      ? "ssh"
      //      : context == ProcessContext.ROOT
      //        ? "root"
      //        : "default";
      //  message ("New context for process: %s", context_str);
    });

    ProcessWatcher.get_instance().watch(this.process);

    this.context_changed.emit(this.process.context);
  }

  private void send_command_completed_notification() {
    var desktop_notifications_enabled =
      Settings.get_default().notify_process_completion;

    if (!desktop_notifications_enabled) { return; }

    var n = new GLib.Notification(_("Command completed"));
    n.set_body(_process.last_foreground_task_command);
    n.set_default_action_and_target("app.focus-tab", "(uu)",
                                    this.window.id,
                                    this.id);
    this.window.application.send_notification(
      process_completed_notification_id(),
      n
    );
  }

  private void withdraw_command_completed_notification() {
    this.window.application?.withdraw_notification(
      process_completed_notification_id()
    );
  }

  // Signal callbacks ==========================================================

  private void on_child_exited(int status) {
    debug("Child exited with code %d", status);
    this.pid = -1;
    if (this.process != null) this.process.ended = true;
    this.process = null;
    this.exit();
  }

  private bool on_key_pressed(
    uint keyval,
    uint keycode,
    Gdk.ModifierType state
  ) {
    if (this.emoji_chooser != null && this.emoji_chooser.visible) return false;
    this.cursor_trail_key(keyval, state);
    var modifiers = state & Gtk.accelerator_get_default_mod_mask();
    if ((keyval == Gdk.Key.Return || keyval == Gdk.Key.KP_Enter) &&
        modifiers == Gdk.ModifierType.SHIFT_MASK) {
      // VTE otherwise sends CR, making Shift+Enter indistinguishable from Enter.
      // LF is the traditional Ctrl+J sequence understood by terminal composers.
      this.feed_child("\n".data);
      return true;
    }

    if (keyval == Gdk.Key.BackSpace && modifiers == Gdk.ModifierType.CONTROL_MASK) {
      // Ctrl+W is the conventional terminal backward-word-delete sequence.
      this.feed_child("\x17".data);
      return true;
    }

    if ((state & Gdk.ModifierType.CONTROL_MASK) == 0) {
      return false;
    }

    switch (Gdk.keyval_name(keyval)) {
      case "c":
        if (
          this.get_has_selection() &&
          Settings.get_default().easy_copy_paste
        ) {
          this.do_copy_clipboard();
          this.unselect_all();
          return true;
        }
        return false;
      case "v":
        if (Settings.get_default().easy_copy_paste) {
          this.do_paste_clipboard();
          return true;
        }
        return false;
    }

    return false;
  }

  public async bool get_can_close(out string command = null) {
    command = null;

    if (this.pid < 0 || this.pty == null) {
      return true;
    }

    var fd = this.pty.fd;
    if (fd == -1) {
      return true;
    }

    // Get terminal's foreground process
    var fgpid = yield get_foreground_process(fd);
    if (fgpid == -1) {
      return false;
    }

    if (fgpid == this.pid) {
      return true;
    }

    command = get_process_cmdline(fgpid);

    return command == null;
  }

  public void zoom_in() {
    this.font_scale = double.min(10, this.font_scale + 0.1);
  }

  public void zoom_out() {
    this.font_scale = double.max(0.1, this.font_scale - 0.1);
  }

  public void zoom_default() {
    this.font_scale = 1.0;
  }

  public void do_paste_clipboard() {
    this.paste_clipboard();
  }

  public void do_copy_clipboard() {
    this.copy_clipboard();
  }

  public async void do_paste_from_selection_clipboard() {
    //  This function does not seem to be working in GTK 4 yet.
    //  this.paste_primary ();

    var clipboard = Gdk.Display.get_default().get_primary_clipboard();
    try {
      var text = yield clipboard.read_text_async(null);
      if (text != null) this.paste_text(text);
    } catch (Error e) {
      warning("%s", e.message);
    }
  }

  public string? get_current_working_directory() {
    string? cwd = this.get_current_directory_uri();

    if (cwd != null) {
      try {
        string path = GLib.Filename.from_uri(cwd, null);
        cwd = path;
      } catch (GLib.ConvertError e) {
        warning("%s", e.message);
        cwd = null;
      }
    }

    return cwd;
  }

  public static string? get_current_working_directory_for_new_session(
    Terminal? previous_terminal = null
  ) {
    var settings = Settings.get_default();
    var mode = settings.working_directory_mode;
    var custom_working_directory = settings.custom_working_directory;

    switch (mode) {
      case WorkingDirectoryMode.CUSTOM:
        return custom_working_directory;
      case WorkingDirectoryMode.HOME_DIRECTORY:
        return GLib.Environment.get_home_dir();
      case WorkingDirectoryMode.PREVIOUS_SESSION:
        if (previous_terminal != null) {
          return previous_terminal.get_current_working_directory()
                 ?? previous_terminal.window.last_known_cwd;
        }
        break;
    }

    return null;
  }

  public void on_before_close() {
    if (this.process != null) this.process.ended = true;
    if (this.attention_timer > 0) {
      Source.remove(this.attention_timer);
      this.attention_timer = 0;
    }
    this.withdraw_command_completed_notification();
  }

  public void clear_scrollback() {
    this.reset(true, true);
    this.feed_child("\x0c".data);
  }
}
