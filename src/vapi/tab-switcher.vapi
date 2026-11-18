// SPDX-License-Identifier: GPL-3.0-or-later
[CCode (cheader_filename = "ephy-tab-switcher.h", cprefix = "Ephy", lower_case_cprefix = "ephy_")]
namespace Gnosis {
  public class TabSwitcherItem : GLib.Object {
    public unowned string get_title();
    public unowned Gdk.Paintable? get_thumbnail();
  }
  public class TabSwitcherModel : GLib.Object {
    public TabSwitcherModel(Adw.TabView view, GLib.Settings settings);
    public bool active { get; }
    public uint selected_index { get; }
    public unowned GLib.ListModel get_items();
    public bool begin(int direction);
    public void move(int delta);
    public void commit();
    public void cancel();
    public void activate(uint index);
    public signal void closed();
  }
  public class TabSwitcher : Adw.Bin {
    [CCode (has_construct_function = false, type = "GtkWidget*")]
    public TabSwitcher(TabSwitcherModel model);
    public uint get_columns();
    public bool contains_widget(Gtk.Widget? widget);
  }
}
