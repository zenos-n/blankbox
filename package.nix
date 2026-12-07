{
  lib,
  stdenv,
  meson,
  ninja,
  pkg-config,
  patchelf,
  vala,
  gettext,
  python3,
  desktop-file-utils,
  wrapGAppsHook4,
  gtk4,
  libadwaita,
  vte-gtk4,
  json-glib,
  pcre2,
  libxml2,
  librsvg,
  libgee,
  graphene,
  dbus,
  xvfb-run,
}:

let
  # GTK's X11 popup frame timing bug is independent of terminal rendering.
  terminalGtk = if gtk4.version == "4.24.1" then gtk4.overrideAttrs (old: {
    patches = (old.patches or []) ++ [ ./patches/gtk424-frame-submit.patch ];
  }) else gtk4;
in stdenv.mkDerivation {
  pname = "blankbox";
  version = "0.15.2.13";
  src = lib.cleanSourceWith {
    src = ./.;
    filter = path: type:
      lib.cleanSourceFilter path type
      && !(builtins.elem (baseNameOf path) [ "_build" "builddir" "result" ]);
  };

  nativeBuildInputs = [
    meson ninja pkg-config patchelf vala gettext python3 desktop-file-utils wrapGAppsHook4
  ];
  buildInputs = [
    terminalGtk libadwaita vte-gtk4 json-glib pcre2 libxml2 librsvg libgee graphene
  ];
  nativeCheckInputs = [ dbus xvfb-run ];

  postPatch = ''
    substituteInPlace build-aux/meson/postinstall.py \
      --replace-fail 'gtk-update-icon-cache' 'gtk4-update-icon-cache'
    patchShebangs build-aux/meson/postinstall.py
  '';

  # Prefer the private GTK over VTE's transitive path without exporting it to children.
  postFixup = ''
    executable="$out/bin/.blankbox-wrapped"
    patchelf --force-rpath --set-rpath "${terminalGtk}/lib:$(patchelf --print-rpath "$executable")" "$executable"
  '';
  doInstallCheck = true;
  installCheckPhase = ''
    env -u LD_LIBRARY_PATH LD_TRACE_LOADED_OBJECTS=1 "$out/bin/.blankbox-wrapped" > libraries.txt
    grep -F '${terminalGtk}/lib/libgtk-4.so.1' libraries.txt
  '';

  doCheck = true;
  checkPhase = ''
    runHook preCheck
    export XDG_DATA_DIRS="$GSETTINGS_SCHEMAS_PATH''${XDG_DATA_DIRS:+:$XDG_DATA_DIRS}"
    dbus-run-session --config-file=${dbus}/share/dbus-1/session.conf -- xvfb-run -a -s "-screen 0 1280x1024x24" env LD_LIBRARY_PATH=${terminalGtk}/lib GDK_BACKEND=x11 GSK_RENDERER=cairo meson test --print-errorlogs
    runHook postCheck
  '';

  meta = {
    description = "Blankbox, a native GNOME terminal based on Black Box";
    homepage = "https://github.com/zenos-n/blankbox";
    license = lib.licenses.gpl3Plus;
    platforms = lib.platforms.linux;
    mainProgram = "blankbox";
  };
}
