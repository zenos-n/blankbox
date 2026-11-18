The ephy-tab-switcher widget and model, gtk/tab-switcher.ui layout and
.gnosis-tab-switcher-surface styles are copied from Gnosis at commit
[bdbb4b480abf8ee46e3a4dc69a8e679bb15eb735](https://github.com/zenos-n/gnosis/tree/bdbb4b480abf8ee46e3a4dc69a8e679bb15eb735/src).
They retain their original GPL-3.0-or-later license and Ephy type names.

Blankbox adaptations: resource prefix, tab-switching-order setting, terminal
render-node thumbnails instead of browser snapshots, and Vala window bindings.
The Blueprint layout is expressed as equivalent GtkBuilder XML.

Arrow navigation counts the allocated grid columns to account for theme padding.
