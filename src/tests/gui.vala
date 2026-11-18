// SPDX-License-Identifier: GPL-3.0-or-later

Terminal.Application test_application;

Gtk.EmojiChooser? find_emoji_picker(Gtk.Widget terminal) {
  for (var child = terminal.get_first_child(); child != null; child = child.get_next_sibling()) {
    if (child is Gtk.EmojiChooser) return child as Gtk.EmojiChooser;
  }
  return null;
}

void capture_emoji_picker(string name) throws Error {
  var tool = Environment.get_variable("BLANKBOX_EMOJI_SCREENSHOT_TOOL");
  if (tool != null) Process.spawn_sync(null,
    { tool, "import", "-window", "root", "/tmp/blankbox-emoji-" + name + ".png" },
    null, 0, null, null, null, null);
}

void test_emoji_placement() throws Error {
  var settings = Terminal.Settings.get_default();
  settings.schema.set_value("terminal-padding", new Variant("(uuuu)", 10u, 10u, 10u, 10u));
  Gtk.Settings.get_default().gtk_enable_animations = false;
  var window = new Terminal.Window(test_application, "sleep 30", "/");
  window.set_default_size(800, 700);
  window.present();
  var terminal = window.active_terminal;
  wait_frames(150);
  terminal.feed("\x1b[2;7H".data);
  wait_frames(50);
  var accels = test_application.get_accels_for_action(Terminal.ACTION_WIN_EMOJI_PICKER);
  bool semicolon = false, colon = false;
  foreach (var accel in accels) {
    uint key;
    Gdk.ModifierType modifiers;
    assert(Gtk.accelerator_parse(accel, out key, out modifiers));
    semicolon |= key == Gdk.Key.semicolon && modifiers ==
      (Gdk.ModifierType.CONTROL_MASK | Gdk.ModifierType.SHIFT_MASK);
    colon |= key == Gdk.Key.colon && modifiers == Gdk.ModifierType.CONTROL_MASK;
  }
  assert(semicolon && colon);
  window.title = "Blankbox emoji keyboard test";
  int64 start = get_monotonic_time();
  var driver = Environment.get_variable("BLANKBOX_EMOJI_KEYBOARD_DRIVER");
  if (driver != null) Process.spawn_command_line_async(driver);
  else assert(((Gtk.Widget) window).activate_action(Terminal.ACTION_WIN_EMOJI_PICKER, null));
  Gtk.EmojiChooser? chooser = null;
  int64 deadline = start + 400 * TimeSpan.MILLISECOND;
  while (get_monotonic_time() < deadline) {
    chooser = find_emoji_picker(terminal);
    if (chooser != null && chooser.get_mapped()) break;
    MainContext.default().iteration(false);
    Thread.usleep(1000);
  }
  assert(chooser != null && chooser.get_mapped());
  int64 painted = 0;
  ulong handler = chooser.get_frame_clock().after_paint.connect(() => {
    if (painted == 0) painted = get_monotonic_time();
  });
  chooser.queue_draw();
  while (painted == 0 && get_monotonic_time() < deadline) {
    MainContext.default().iteration(false);
    Thread.usleep(1000);
  }
  SignalHandler.disconnect(chooser.get_frame_clock(), handler);
  assert(painted != 0 && painted < deadline);
  Test.message("Cold emoji picker first frame: %.1f ms", (painted - start) / 1000.0);
  assert(chooser.position == Gtk.PositionType.BOTTOM);
  Gdk.Rectangle anchor;
  assert(chooser.get_pointing_to(out anchor));
  assert(anchor.x == 6 * terminal.get_char_width());
  assert(anchor.y == terminal.get_char_height());
  assert(anchor.width == terminal.get_char_width());
  assert(anchor.height == terminal.get_char_height());
  var popup = ((Gtk.Native) chooser).get_surface() as Gdk.Popup;
  assert(popup != null);
  assert(popup.get_surface_anchor() == Gdk.Gravity.NORTH);
  capture_emoji_picker("below");
  chooser.popdown();
  wait_frames(30);
  assert(!chooser.visible);

  terminal.feed("\x1b[%ld;7H".printf(terminal.get_row_count() - 1).data);
  wait_frames(50);
  // Positioning must work with accessibility disabled too.
  terminal.enable_a11y = false;
  assert(((Gtk.Widget) window).activate_action(Terminal.ACTION_WIN_EMOJI_PICKER, null));
  wait_frames(50);
  assert(chooser.position == Gtk.PositionType.TOP);
  assert(chooser.get_pointing_to(out anchor));
  capture_emoji_picker("above");
  assert(popup.get_surface_anchor() == Gdk.Gravity.SOUTH);
  chooser.popdown();
  for (int i = 0; i < 80; i++) terminal.feed("scrollback\r\n".data);
  wait_frames(100);
  terminal.vadjustment.value = terminal.vadjustment.lower;
  terminal.show_emoji_picker();
  wait_frames(50);
  assert(chooser.get_pointing_to(out anchor));
  assert(anchor.y >= 0 && anchor.y < terminal.get_height());
  terminal.visible = false;
  assert(!chooser.visible);
  terminal.on_before_close();
  window.destroy();
}

void test_emoji_insertion() throws Error {
  string emoji = "🧑🏽‍💻";
  var directory = DirUtils.make_tmp("blankbox-emoji-XXXXXX");
  var output = directory + "/input";
  var ready = directory + "/ready";
  var script = "stty raw -echo; touch " + Shell.quote(ready) +
    "; head -c %d > ".printf(emoji.length) + Shell.quote(output);
  var window = new Terminal.Window(test_application, "sh -c " + Shell.quote(script), "/");
  window.present();
  var terminal = window.active_terminal;
  int64 deadline = get_monotonic_time() + 5 * TimeSpan.SECOND;
  while ((!FileUtils.test(ready, FileTest.EXISTS) || terminal.pid <= 0 || !terminal.get_mapped()) &&
         get_monotonic_time() < deadline)
    wait_frames(10);
  assert(FileUtils.test(ready, FileTest.EXISTS));
  assert(terminal.pid > 0 && terminal.get_mapped());
  assert(((Gtk.Widget) window).activate_action(Terminal.ACTION_WIN_EMOJI_PICKER, null));
  var chooser = find_emoji_picker(terminal);
  assert(chooser != null && chooser.get_mapped());
  // Search-field editing must not send the terminal's Ctrl+Backspace binding.
  var controllers = terminal.observe_controllers();
  for (uint i = 0; i < controllers.get_n_items(); i++) {
    var keys = controllers.get_item(i) as Gtk.EventControllerKey;
    if (keys != null && keys.name == "terminal-input")
      assert(!keys.key_pressed(Gdk.Key.BackSpace, 0, Gdk.ModifierType.CONTROL_MASK));
  }
  chooser.emoji_picked(emoji);
  deadline = get_monotonic_time() + 5 * TimeSpan.SECOND;
  string bytes = "";
  while (get_monotonic_time() < deadline) {
    if (FileUtils.test(output, FileTest.EXISTS)) {
      FileUtils.get_contents(output, out bytes);
      if (bytes.length >= emoji.length) break;
    }
    wait_frames(10);
  }
  if (bytes != emoji) Test.message("Emoji PTY output %d/%d bytes: %s (%s)",
    bytes.length, emoji.length, bytes.escape(), output);
  assert(bytes == emoji);
  terminal.on_before_close();
  window.destroy();
  FileUtils.unlink(ready);
  FileUtils.unlink(output);
  DirUtils.remove(directory);
}

void test_modified_key_input() throws Error {
  var directory = DirUtils.make_tmp("blankbox-keyboard-XXXXXX");
  var output = directory + "/input";
  var ready = directory + "/ready";
  var script = "stty raw -echo; touch " + Shell.quote(ready) +
    "; head -c 2 > " + Shell.quote(output);
  var window = new Terminal.Window(test_application, null, "/", true);
  var terminal = new Terminal.Terminal(window, "sh -c " + Shell.quote(script), "/");
  int64 deadline = get_monotonic_time() + 5 * TimeSpan.SECOND;
  while (!FileUtils.test(ready, FileTest.EXISTS) && get_monotonic_time() < deadline)
    wait_frames(10);
  assert(FileUtils.test(ready, FileTest.EXISTS));
  Gtk.EventControllerKey? keys = null;
  var controllers = terminal.observe_controllers();
  for (uint i = 0; i < controllers.get_n_items(); i++) {
    var controller = controllers.get_item(i) as Gtk.EventControllerKey;
    if (controller != null && controller.name == "terminal-input") keys = controller;
  }
  assert(keys != null && keys.propagation_phase == Gtk.PropagationPhase.CAPTURE);
  assert(!keys.key_pressed(Gdk.Key.Return, 0, 0));
  assert(!keys.key_pressed(Gdk.Key.Return, 0,
    Gdk.ModifierType.SHIFT_MASK | Gdk.ModifierType.CONTROL_MASK));
  assert(!keys.key_pressed(Gdk.Key.BackSpace, 0, 0));
  assert(!keys.key_pressed(Gdk.Key.BackSpace, 0,
    Gdk.ModifierType.CONTROL_MASK | Gdk.ModifierType.ALT_MASK));
  assert(keys.key_pressed(Gdk.Key.Return, 0, Gdk.ModifierType.SHIFT_MASK));
  assert(keys.key_pressed(Gdk.Key.BackSpace, 0, Gdk.ModifierType.CONTROL_MASK));
  string bytes = "";
  while (get_monotonic_time() < deadline) {
    if (FileUtils.test(output, FileTest.EXISTS)) {
      FileUtils.get_contents(output, out bytes);
      if (bytes.length == 2) break;
    }
    wait_frames(10);
  }
  assert(bytes == "\n\x17");
  terminal.on_before_close();
  window.destroy();
  FileUtils.unlink(ready);
  FileUtils.unlink(output);
  DirUtils.remove(directory);
}

void test_search_keeps_url_matches() throws Error {
  var app = test_application;
  var window = new Terminal.Window(app, null, "/", true);
  assert(window.get_help_overlay() != null);
  var terminal = new Terminal.Terminal(window, "true", "/");
  var toolbar = new Terminal.SearchToolbar();
  toolbar.terminal = terminal;

  var regex = new Vte.Regex.for_match("https://example\\.com", -1, PCRE2.Flags.MULTILINE);
  int before = terminal.match_add_regex(regex, 0);
  toolbar.close();
  int after = terminal.match_add_regex(regex, 0);
  assert(after > before);
  terminal.on_before_close();
  window.destroy();
}

void test_application_styles() throws Error {
  var app = test_application;
  var css = resources_lookup_data(app.resource_base_path + "/style.css", ResourceLookupFlags.NONE);
  assert(css.get_size() > 0);

  var switcher = new Terminal.StyleSwitcher();
  int minimum, natural;
  switcher.measure(Gtk.Orientation.VERTICAL, -1, out minimum, out natural, null, null);
  assert(minimum >= 44);

  var settings = Terminal.Settings.get_default();
  settings.pretty = true;
  Terminal.ThemeProvider.get_default().apply_theming();
  Gdk.RGBA color;
  assert(switcher.get_style_context().lookup_color("accent_bg_color", out color));
  var expected = Adw.StyleManager.get_default().get_accent_color_rgba();
  assert(expected != null);
  assert(color.equal(expected));

  var filename = Environment.get_variable("BLACKBOX_TEST_SCREENSHOT");
  if (filename != null) {
    switcher.valign = Gtk.Align.START;
    var window = new Gtk.Window() {
      child = switcher, default_width = 280, default_height = 72, resizable = false,
    };
    window.present();
    int64 deadline = get_monotonic_time() + TimeSpan.SECOND / 4;
    while (get_monotonic_time() < deadline) {
      MainContext.default().iteration(false);
      Thread.usleep(1000);
    }
    var paintable = new Gtk.WidgetPaintable(switcher);
    var snapshot = new Gtk.Snapshot();
    paintable.snapshot(snapshot, switcher.get_width(), switcher.get_height());
    var node = snapshot.to_node();
    assert(node != null);
    var renderer = window.get_renderer();
    Test.message("Renderer: %s; desktop accent: %s", renderer.get_type().name(), expected.to_string());
    assert(renderer.render_texture(node, null).save_to_png(filename));
    window.destroy();
  }
}

void test_command_cache_lifetime() {
  var process = new Terminal.Process();
  var command = process.get_command(Posix.getpid());
  assert(command != null && command != "");
  assert(process.get_command(Posix.getpid()) == command);
}

void test_cursor_trail_lifecycle() {
  var trail = new Terminal.CursorTrail();
  int64 start = TimeSpan.SECOND;
  assert(!trail.move(Graphene.Rect().init(0, 0, 10, 20), start, 10, 20));
  assert(trail.move(Graphene.Rect().init(10, 0, 10, 20), start, 10, 20));
  assert(trail.active(start));
  assert(trail.move(Graphene.Rect().init(110, 0, 10, 20), start, 10, 20));
  assert(trail.active(start));
  int64 halfway = start + Terminal.CursorTrail.DURATION / 2;
  var before = trail.tail(halfway);
  assert(before.x > 15 && before.x < 115);
  assert(trail.move(Graphene.Rect().init(210, 0, 10, 20), halfway, 10, 20));
  var after = trail.tail(halfway);
  assert((before.x - after.x).abs() < 0.001f);
  assert(!trail.active(halfway + Terminal.CursorTrail.DURATION));
  trail.reset();
  assert(!trail.active(halfway));
  assert(!trail.move(Graphene.Rect().init(0, 100, 10, 20), halfway, 10, 20));
}

void test_cursor_shapes() {
  var window = new Terminal.Window(test_application, null, "/", true);
  var terminal = new Terminal.Terminal(window, "true", "/");
  window.content = terminal;
  window.set_default_size(600, 300);
  window.present();
  wait_frames(100);
  terminal.feed("\x1b[4;10H".data);
  wait_frames(50);
  Graphene.Rect block, beam, underline;
  terminal.set_cursor_shape(Vte.CursorShape.BLOCK);
  assert(terminal.get_cursor_bounds(out block));
  terminal.set_cursor_shape(Vte.CursorShape.IBEAM);
  assert(terminal.get_cursor_bounds(out beam));
  terminal.set_cursor_shape(Vte.CursorShape.UNDERLINE);
  assert(terminal.get_cursor_bounds(out underline));
  // CSS padding belongs to GTK's outer snapshot transform, not the cell offset.
  assert(beam.origin.x == 9 * terminal.get_char_width());
  assert(beam.size.width < block.size.width);
  assert(beam.origin.x == block.origin.x);
  assert(beam.size.height <= block.size.height);
  assert(underline.size.height < block.size.height);
  assert(underline.origin.y > block.origin.y);
  assert(underline.size.width == block.size.width);
  foreach (var shape in new Graphene.Rect[] { block, beam, underline }) {
    var trail = new Terminal.CursorTrail();
    int64 now = TimeSpan.SECOND;
    assert(!trail.move(shape, now, block.size.width, block.size.height));
    var next = shape;
    next.origin.x += block.size.width;
    assert(trail.move(next, now, block.size.width, block.size.height));
    // A single Backspace must animate even after the previous trail settles.
    now += Terminal.CursorTrail.DURATION;
    assert(trail.move(shape, now, block.size.width, block.size.height));
    assert(trail.tail(now).equal(next.get_center()));
    next.origin.y += 3 * block.size.height;
    assert(trail.move(next, now, block.size.width, block.size.height));
    assert(trail.target.equal(next));
  }
  terminal.grab_focus();
  foreach (var shape in new Vte.CursorShape[] {
    Vte.CursorShape.BLOCK, Vte.CursorShape.IBEAM, Vte.CursorShape.UNDERLINE
  }) {
    terminal.set_cursor_shape(shape);
    terminal.feed("\x1b[4;10H".data);
    wait_frames(250);
    Graphene.Rect before, after;
    assert(terminal.get_cursor_bounds(out before));
    terminal.cursor_trail_key(Gdk.Key.BackSpace, 0);
    terminal.feed("\b \b".data);
    wait_frames(40);
    assert(terminal.get_cursor_bounds(out after));
    assert(before.origin.x - after.origin.x == terminal.get_char_width());
    if (terminal.has_focus && Gtk.Settings.get_default().gtk_enable_animations)
      assert(terminal.cursor_trail_animating);
  }
  terminal.set_cursor_shape(Vte.CursorShape.IBEAM);
  wait_frames(250);
  terminal.cursor_trail_key(Gdk.Key.a, 0);
  terminal.feed("a".data);
  wait_frames(40);
  assert(!terminal.cursor_trail_animating);
  terminal.cursor_trail_key(Gdk.Key.Left, 0);
  terminal.feed("\x1b[D".data);
  wait_frames(40);
  if (terminal.has_focus && Gtk.Settings.get_default().gtk_enable_animations)
    assert(terminal.cursor_trail_animating);
  terminal.cursor_trail_key(Gdk.Key.b, 0);
  terminal.feed("b".data);
  wait_frames(40);
  assert(!terminal.cursor_trail_animating);
  terminal.on_before_close();
  window.destroy();
}

void wait_frames(uint milliseconds) {
  int64 deadline = get_monotonic_time() + milliseconds * TimeSpan.MILLISECOND;
  while (get_monotonic_time() < deadline) {
    MainContext.default().iteration(false);
    Thread.usleep(1000);
  }
}

void test_cursor_geometry_and_animation() {
  var settings = Terminal.Settings.get_default();
  settings.cursor_trail = true;
  var window = new Terminal.Window(test_application, null, "/", true);
  var terminal = new Terminal.Terminal(window, "true", "/");
  window.content = terminal;
  window.set_default_size(600, 300);
  window.resizable = false;
  window.present();
  terminal.grab_focus();
  terminal.feed("first\r\nsecond\r\n日本語".data);
  wait_frames(250);
  Graphene.Rect bounds;
  assert(terminal.get_cursor_bounds(out bounds));
  assert(bounds.origin.y >= terminal.get_char_height() * 2);
  assert(bounds.origin.x >= terminal.get_char_width() * 6);

  terminal.set_scrollback_lines(2);
  for (int i = 0; i < 100; i++) terminal.feed("scrollback\r\n".data);
  wait_frames(250);
  assert(terminal.get_cursor_bounds(out bounds));
  assert(bounds.origin.y < terminal.get_height());

  terminal.feed("\x1b[H".data);
  wait_frames(250);
  terminal.cursor_trail_key(Gdk.Key.Right, 0);
  terminal.feed("\x1b[8;35H".data);
  wait_frames(40);
  if (terminal.has_focus && Gtk.Settings.get_default().gtk_enable_animations) {
    assert(terminal.cursor_trail_animating);
    if (Environment.get_variable("BLACKBOX_TEST_SCREENSHOT") != null) {
      var paintable = new Gtk.WidgetPaintable(terminal);
      var snapshot = new Gtk.Snapshot();
      paintable.snapshot(snapshot, terminal.get_width(), terminal.get_height());
      var node = snapshot.to_node();
      assert(node != null);
      assert(window.get_renderer().render_texture(node, null)
        .save_to_png("/tmp/blackbox-cursor-trail.png"));
    }
  } else {
    Test.message("Cursor animation requires focus and enabled desktop animations");
  }
  wait_frames(250);
  assert(!terminal.cursor_trail_animating);
  settings.cursor_trail = false;
  terminal.feed("\x1b[H".data);
  wait_frames(40);
  assert(!terminal.cursor_trail_animating);
  terminal.on_before_close();
  window.destroy();
}

void test_cursor_color_preference() {
  var settings = Terminal.Settings.get_default();
  assert(!settings.schema.get_default_value("cursor-use-accent").get_boolean());
  settings.schema.reset("cursor-use-accent");
  var window = new Terminal.Window(test_application, null, "/", true);
  var terminal = new Terminal.Terminal(window, "true", "/");
  var preferences = new Terminal.PreferencesWindow(window, test_application);
  var row = preferences.get_template_child(typeof(Terminal.PreferencesWindow),
    "cursor_accent_switch_row") as Adw.SwitchRow;
  assert(row != null && !row.active);
  var white = Gdk.RGBA() { red = 1, green = 1, blue = 1, alpha = 1 };
  assert(terminal.get_cursor_color().equal(white));
  row.active = true;
  assert(settings.cursor_use_accent);
  assert(terminal.get_cursor_color().equal(Adw.StyleManager.get_default().get_accent_color_rgba()));
  settings.schema.set_boolean("cursor-use-accent", false);
  assert(!row.active);
  assert(terminal.get_cursor_color().equal(white));
  terminal.on_before_close();
  window.destroy();
}

void collect_tab_buttons(Gtk.Widget root, Gee.ArrayList<Adw.TabButton> buttons) {
  if (root is Adw.TabButton) buttons.add((Adw.TabButton) root);
  for (var child = root.get_first_child(); child != null; child = child.get_next_sibling()) {
    collect_tab_buttons(child, buttons);
  }
}

void test_tab_overview() {
  var settings = Terminal.Settings.get_default();
  settings.fill_tabs = true;
  settings.show_headerbar = true;
  var window = new Terminal.Window(test_application, "sleep 5", "/");
  window.set_default_size(720, 440);
  window.resizable = false;
  window.present();
  wait_frames(200);
  var buttons = new Gee.ArrayList<Adw.TabButton>();
  collect_tab_buttons(window.tab_overview.child, buttons);
  assert(buttons.size == 2);
  foreach (var button in buttons) {
    assert(button.view == window.tab_view);
    assert(((Gtk.Box) button.parent).spacing >= 6);
  }
  assert(buttons[0].activate_action("overview.open", null));
  assert(window.tab_overview.open);
  window.tab_overview.open = false;
  wait_frames(200);
  window.new_tab("sleep 5", "/");
  window.new_tab("sleep 5", "/");
  wait_frames(200);
  assert(buttons[1].activate_action("overview.open", null));
  assert(window.tab_overview.open);
  int count = window.tab_view.n_pages;
  var created = window.tab_overview.create_tab();
  assert(window.tab_view.n_pages == count + 1);
  assert(created == window.tab_view.selected_page);
  wait_frames(650);
  var paintable = new Gtk.WidgetPaintable(window.tab_overview);
  var snapshot = new Gtk.Snapshot();
  paintable.snapshot(snapshot, window.tab_overview.get_width(), window.tab_overview.get_height());
  var node = snapshot.to_node();
  assert(node != null);
  var texture = window.get_renderer().render_texture(node, null);
  int width = texture.get_width();
  var pixels = new uint8[width * texture.get_height() * 4];
  texture.download(pixels, width * 4);
  int header = (24 * width + width / 2 - 80) * 4;
  int body = (texture.get_height() / 2 * width + 8) * 4;
  for (int channel = 0; channel < 3; channel++) {
    assert(((int) pixels[header + channel] - pixels[body + channel]).abs() <= 1);
  }
  if (Environment.get_variable("BLACKBOX_TEST_SCREENSHOT") != null) {
    assert(texture.save_to_png("/tmp/blackbox-tab-overview.png"));
  }
  for (int i = 0; i < window.tab_view.n_pages; i++) {
    ((Terminal.TerminalTab) window.tab_view.get_nth_page(i).child).on_before_close();
  }
  window.destroy();
}

void test_floating_tab_overview() {
  var settings = Terminal.Settings.get_default();
  settings.fill_tabs = true;
  settings.floating_controls = true;
  settings.floating_controls_hover_area = 10;
  settings.delay_before_showing_floating_controls = 400;
  settings.show_headerbar = true;
  var window = new Terminal.Window(test_application, "sleep 10", "/");
  window.set_default_size(720, 440);
  window.resizable = false;
  window.present();
  wait_frames(350);
  settings.schema.set_boolean("show-headerbar", false);
  wait_frames(350);
  Gtk.EventControllerMotion? motion = null;
  var controllers = window.observe_controllers();
  for (uint i = 0; i < controllers.get_n_items(); i++) {
    var controller = controllers.get_item(i) as Gtk.EventControllerMotion;
    if (controller != null && controller.name == "floating-controls") {
      motion = controller;
    }
  }
  assert(motion != null);
  motion.propagation_phase = Gtk.PropagationPhase.NONE;
  motion.motion(10, 300);
  motion.motion(10, 1);
  wait_frames(700);
  var buttons = new Gee.ArrayList<Adw.TabButton>();
  collect_tab_buttons(window.tab_overview.child, buttons);
  assert(buttons.size == 2);
  assert(buttons[0].get_mapped());
  Graphene.Rect bounds;
  assert(buttons[0].compute_bounds(window, out bounds));
  var center = bounds.get_center();
  motion.motion(center.x, center.y);
  wait_frames(50);
  var picked = window.pick(center.x, center.y, Gtk.PickFlags.DEFAULT);
  assert(picked != null && (picked == buttons[0] || picked.is_ancestor(buttons[0])));
  assert(((Gtk.Widget) buttons[0]).activate());
  wait_frames(300);
  assert(window.tab_overview.open);
  window.tab_overview.open = false;
  wait_frames(300);
  motion.motion(10, 300);
  wait_frames(300);
  assert(!buttons[0].get_mapped());
  motion.motion(10, 1);
  wait_frames(700);
  assert(buttons[0].get_mapped());
  assert(((Gtk.Widget) buttons[0]).activate());
  wait_frames(300);
  assert(window.tab_overview.open);
  ((Terminal.TerminalTab) window.tab_view.selected_page.child).on_before_close();
  window.destroy();
  settings.show_headerbar = true;
}

Gtk.EventControllerKey tab_switcher_keys(Terminal.Window window) {
  var controllers = window.observe_controllers();
  for (uint i = 0; i < controllers.get_n_items(); i++) {
    var controller = controllers.get_item(i) as Gtk.EventControllerKey;
    if (controller != null && controller.name == "tab-switching") return controller;
  }
  assert_not_reached();
}

Gnosis.TabSwitcher? find_tab_switcher(Gtk.Widget widget) {
  if (widget is Gnosis.TabSwitcher) return (Gnosis.TabSwitcher) widget;
  for (var child = widget.get_first_child(); child != null; child = child.get_next_sibling()) {
    var result = find_tab_switcher(child);
    if (result != null) return result;
  }
  return null;
}

void test_recent_tab_order() {
  var settings = Terminal.Settings.get_default();
  assert(settings.schema.get_default_value("tab-switching-order").get_uint32() == 0);
  var view = new Adw.TabView();
  var model = new Gnosis.TabSwitcherModel(view, settings.schema);
  assert(!model.begin(1));
  var a = view.append(new Gtk.Label("A")); a.title = "A";
  assert(!model.begin(1));
  var b = view.append(new Gtk.Label("B")); b.title = "B";
  var c = view.append(new Gtk.Label("C")); c.title = "C";
  var d = view.append(new Gtk.Label("D")); d.title = "D";
  view.selected_page = d;
  settings.tab_switching_order = 0;
  assert(model.begin(1) && model.selected_index == 0);
  assert(view.selected_page == d);
  model.commit(); assert(view.selected_page == a);
  model.begin(-1); model.commit(); assert(view.selected_page == d);

  settings.tab_switching_order = 1;
  view.selected_page = c; view.selected_page = a;
  view.selected_page = b; view.selected_page = d;
  assert(model.begin(1));
  assert(((Gnosis.TabSwitcherItem) model.get_items().get_item(1)).get_title() == "B");
  assert(model.selected_index == 1 && view.selected_page == d);
  model.begin(1); model.begin(1); assert(model.selected_index == 3);
  model.begin(1); assert(model.selected_index == 0);
  model.move(-1); model.commit(); assert(view.selected_page == c);
  model.begin(1); model.commit(); assert(view.selected_page == d);
  model.begin(1); model.cancel(); assert(view.selected_page == d);
  assert(!model.active && model.get_items().get_n_items() == 0);
  model.begin(1); model.activate(1); assert(view.selected_page == c);

  assert(view.reorder_page(d, 0));
  model.begin(1); model.commit(); assert(view.selected_page == d);
  model.begin(1);
  view.close_page(b);
  assert(!model.active && view.n_pages == 3);
  var other = new Adw.TabView();
  other.append(new Gtk.Label("E"));
  model.begin(1); view.transfer_page(d, other, 1);
  assert(!model.active);
  view.selected_page = c;
  model.begin(1); model.commit(); assert(view.selected_page == a);
  model.begin(1); settings.tab_switching_order = 0; assert(!model.active);
  model.begin(1); model.commit(); assert(view.selected_page == c);
  model.begin(1); view.selected_page = a; assert(!model.active);
}

void collect_switcher_pictures(Gtk.Widget widget, Gee.ArrayList<Gtk.Picture> pictures) {
  if (widget is Gtk.Picture) pictures.add((Gtk.Picture) widget);
  for (var child = widget.get_first_child(); child != null; child = child.get_next_sibling())
    collect_switcher_pictures(child, pictures);
}

void test_tab_switcher_overlay() {
  var settings = Terminal.Settings.get_default();
  settings.show_headerbar = false;
  settings.floating_controls = true;
  settings.tab_switching_order = 0;
  var window = new Terminal.Window(test_application, "sleep 30", "/");
  window.set_default_size(800, 600);
  window.present();
  wait_frames(150);
  window.active_terminal.feed("First terminal preview\r\n".data);
  wait_frames(50);
  var a = window.tab_view.selected_page;
  window.new_tab("sleep 30", "/");
  wait_frames(150);
  window.active_terminal.feed("Second terminal preview\r\n".data);
  wait_frames(50);
  var b = window.tab_view.selected_page;
  window.new_tab("sleep 30", "/");
  wait_frames(150);
  window.active_terminal.feed("Third terminal preview\r\n".data);
  wait_frames(50);
  var c = window.tab_view.selected_page;
  a.title = "First terminal"; b.title = "Second terminal"; c.title = "Third terminal";
  var keys = tab_switcher_keys(window);
  var switcher = find_tab_switcher(window);
  assert(switcher != null && !switcher.visible);
  window.title = "Blankbox tab switcher keyboard test";
  int64 start = get_monotonic_time();
  int64 painted = 0;
  ulong handler = window.get_frame_clock().after_paint.connect(() => {
    if (painted == 0 && switcher.get_mapped()) painted = get_monotonic_time();
  });
  var driver = Environment.get_variable("BLANKBOX_SWITCHER_KEYBOARD_DRIVER");
  if (driver == null) assert(keys.key_pressed(Gdk.Key.Tab, 0, Gdk.ModifierType.CONTROL_MASK));
  else {
    try { Process.spawn_command_line_async(driver); }
    catch (Error e) { error("%s", e.message); }
  }
  int64 deadline = start + 400 * TimeSpan.MILLISECOND;
  while (painted == 0 && get_monotonic_time() < deadline) {
    MainContext.default().iteration(false); Thread.usleep(1000);
  }
  SignalHandler.disconnect(window.get_frame_clock(), handler);
  assert(painted != 0 && painted < deadline);
  Test.message("Cold tab switcher first frame: %.1f ms", (painted - start) / 1000.0);
  assert(window.tab_view.selected_page == c && switcher.visible);
  wait_frames(50);
  assert(switcher.get_columns() == 2);
  var pictures = new Gee.ArrayList<Gtk.Picture>();
  collect_switcher_pictures(switcher, pictures);
  assert(pictures.size == 3);
  foreach (var picture in pictures) {
    assert(picture.paintable != null);
    assert(picture.paintable.get_intrinsic_width() == 160);
    assert(picture.paintable.get_intrinsic_height() == 100);
    var preview = new Gtk.Snapshot();
    picture.paintable.snapshot(preview, 160, 100);
    var node = preview.to_node();
    assert(node != null);
    var image = window.get_renderer().render_texture(node, null);
    var pixels = new uint8[image.get_width() * image.get_height() * 4];
    image.download(pixels, image.get_width() * 4);
    // Text must be present in the previews of all three visited terminals.
    bool text_visible = false;
    for (int i = 0; i < pixels.length; i += 4)
      text_visible |= pixels[i] > 100 && pixels[i+1] > 100 && pixels[i+2] > 100;
    assert(text_visible);
  }
  if (Environment.get_variable("BLACKBOX_TEST_SCREENSHOT") != null) {
    var paintable = new Gtk.WidgetPaintable(window);
    var snapshot = new Gtk.Snapshot();
    paintable.snapshot(snapshot, window.get_width(), window.get_height());
    var node = snapshot.to_node();
    var texture = window.get_renderer().render_texture(node, null);
    assert(texture.save_to_png("/tmp/blankbox-tab-switcher.png"));
  }
  keys.key_released(Gdk.Key.Control_L, 0, Gdk.ModifierType.CONTROL_MASK);
  assert(!switcher.visible && window.tab_view.selected_page == a);
  assert(window.active_terminal.has_focus);
  keys.key_pressed(Gdk.Key.Tab, 0, Gdk.ModifierType.CONTROL_MASK);
  keys.key_pressed(Gdk.Key.Escape, 0, Gdk.ModifierType.CONTROL_MASK);
  assert(!switcher.visible && window.tab_view.selected_page == a);
  keys.key_pressed(Gdk.Key.Tab, 0, Gdk.ModifierType.CONTROL_MASK);
  keys.key_pressed(Gdk.Key.Right, 0, Gdk.ModifierType.CONTROL_MASK);
  keys.key_pressed(Gdk.Key.Return, 0, Gdk.ModifierType.CONTROL_MASK);
  assert(!switcher.visible && window.tab_view.selected_page == c);
  keys.key_pressed(Gdk.Key.ISO_Left_Tab, 0,
    Gdk.ModifierType.CONTROL_MASK | Gdk.ModifierType.SHIFT_MASK);
  keys.key_released(Gdk.Key.Control_R, 0, 0);
  assert(window.tab_view.selected_page == b);
  keys.key_pressed(Gdk.Key.Tab, 0, Gdk.ModifierType.CONTROL_MASK);
  wait_frames(30);
  keys.key_pressed(Gdk.Key.Up, 0, Gdk.ModifierType.CONTROL_MASK);
  keys.key_released(Gdk.Key.Control_L, 0, 0);
  assert(window.tab_view.selected_page == a);
  keys.key_pressed(Gdk.Key.Tab, 0, Gdk.ModifierType.CONTROL_MASK);
  var grid = switcher.get_template_child(typeof(Gnosis.TabSwitcher), "grid") as Gtk.FlowBox;
  assert(grid != null);
  grid.child_activated(grid.get_child_at_index(1));
  assert(!switcher.visible && window.tab_view.selected_page == b);
  keys.key_pressed(Gdk.Key.Tab, 0, Gdk.ModifierType.CONTROL_MASK);
  var controllers = window.observe_controllers();
  for (uint i = 0; i < controllers.get_n_items(); i++) {
    var controller = controllers.get_item(i) as Gtk.GestureClick;
    if (controller != null && controller.name == "tab-switcher-outside") controller.pressed(1, 2, 550);
  }
  assert(!switcher.visible && window.tab_view.selected_page == b);
  // The same copied layout fits one column in a narrow terminal.
  window.set_default_size(360, 500);
  wait_frames(100);
  keys.key_pressed(Gdk.Key.Tab, 0, Gdk.ModifierType.CONTROL_MASK);
  wait_frames(50);
  assert(switcher.get_columns() == 1);
  keys.key_pressed(Gdk.Key.Escape, 0, Gdk.ModifierType.CONTROL_MASK);
  for (int i = 0; i < window.tab_view.n_pages; i++)
    ((Terminal.TerminalTab) window.tab_view.get_nth_page(i).child).on_before_close();
  window.destroy();
}

void test_tab_switcher_many_tabs() {
  var window = new Terminal.Window(test_application, null, "/", true);
  for (int i = 0; i < 100; i++) {
    var page = window.tab_view.append(new Gtk.Label("Terminal %d".printf(i)));
    page.title = "Terminal %d".printf(i);
  }
  window.present(); wait_frames(100);
  var keys = tab_switcher_keys(window);
  var switcher = find_tab_switcher(window);
  int64 painted = 0;
  ulong handler = window.get_frame_clock().after_paint.connect(() => {
    if (painted == 0) painted = get_monotonic_time();
  });
  for (int action = 0; action < 3; action++) {
    painted = 0;
    int64 start = get_monotonic_time();
    if (action == 0) keys.key_pressed(Gdk.Key.Tab, 0, Gdk.ModifierType.CONTROL_MASK);
    else if (action == 1) keys.key_pressed(Gdk.Key.Down, 0, Gdk.ModifierType.CONTROL_MASK);
    else keys.key_released(Gdk.Key.Control_L, 0, 0);
    int64 deadline = start + 400 * TimeSpan.MILLISECOND;
    window.queue_draw();
    while (painted == 0 && get_monotonic_time() < deadline) {
      MainContext.default().iteration(false); Thread.usleep(1000);
    }
    assert(painted != 0 && painted < deadline);
    Test.message("100-tab switcher action %d first frame: %.1f ms", action, (painted - start) / 1000.0);
  }
  SignalHandler.disconnect(window.get_frame_clock(), handler);
  assert(!switcher.visible);
  window.destroy();
}

void test_closed_session_is_released() {
  var settings = Terminal.Settings.get_default();
  settings.context_aware_header_bar = false;
  settings.show_headerbar = false;
  Terminal.Process? process = new Terminal.Process() {
    pid = Posix.getpid(), terminal_fd = -1, ended = true,
  };
  bool released = false;
  process.weak_ref(() => { released = true; });
  Terminal.ProcessWatcher.get_instance().watch(process);
  process = null;
  int64 deadline = get_monotonic_time() + 3 * TimeSpan.SECOND;
  while (!released && get_monotonic_time() < deadline) {
    MainContext.default().iteration(false);
    Thread.usleep(1000);
  }
  assert(released);
}

int main(string[] args) {
  Test.init(ref args);
  bool process_only = Environment.get_variable("BLACKBOX_TEST_PROCESS_ONLY") != null;
  if (!process_only && !Gtk.init_check()) {
    Test.message("GTK regressions require a display; use xvfb-run -a meson test -C _build");
    return 77;
  }
  if (!process_only) {
    Adw.init();
    test_application = new Terminal.Application();
    test_application.set_flags(test_application.flags | ApplicationFlags.NON_UNIQUE);
    try { test_application.register(null); }
    catch (Error e) { error("%s", e.message); }
    Test.add_func("/appearance/resources-and-accent", () => {
      try { test_application_styles(); }
      catch (Error e) { error("%s", e.message); }
    });
    Test.add_func("/cursor/shapes", test_cursor_shapes);
    Test.add_func("/cursor/geometry-and-animation", test_cursor_geometry_and_animation);
    Test.add_func("/cursor/color-preference", test_cursor_color_preference);
    Test.add_func("/emoji/placement-and-feedback", () => {
      try { test_emoji_placement(); } catch (Error e) { error("%s", e.message); }
    });
    Test.add_func("/emoji/pty-insertion", () => {
      try { test_emoji_insertion(); } catch (Error e) { error("%s", e.message); }
    });
    Test.add_func("/tabs/overview", test_tab_overview);
    Test.add_func("/tabs/floating-overview", test_floating_tab_overview);
    Test.add_func("/tabs/recent-order", test_recent_tab_order);
    Test.add_func("/tabs/switcher-overlay", test_tab_switcher_overlay);
    Test.add_func("/tabs/switcher-many-tabs", test_tab_switcher_many_tabs);
    Test.add_func("/keyboard/modified-key-input", () => {
      try { test_modified_key_input(); } catch (Error e) { error("%s", e.message); }
    });
    Test.add_func("/search/keeps-url-matches", () => {
    try { test_search_keeps_url_matches(); }
    catch (Error e) { error("%s", e.message); }
    });
  }
  Test.add_func("/process/command-cache", test_command_cache_lifetime);
  Test.add_func("/process/closed-session-release", test_closed_session_is_released);
  Test.add_func("/cursor/trail-lifecycle", test_cursor_trail_lifecycle);
  return Test.run();
}
