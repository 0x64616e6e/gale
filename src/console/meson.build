console_sources = files(
  'main.vala',
)

console_dependencies = [
  config_dep,
  gtk,
  gee,
  gmime,
  libadwaita,
  webkitgtk,
  engine_dep,
]

console_resources = gnome.compile_resources('io.github.dragosboca.GaleConsole',
  files('io.github.dragosboca.GaleConsole.gresource.xml'),
)

console = executable('gale-console',
  [ console_sources, console_resources ],
  dependencies: console_dependencies,
  vala_args: gale_vala_args,
  c_args: gale_c_args,
)
