console_sources = files(
  'main.vala',
)

console_dependencies = [
  config_dep,
  gtk,
  gee,
  gmime,
  webkit2gtk,
  engine_dep,
]

console = executable('gale-console',
  console_sources,
  dependencies: console_dependencies,
  vala_args: gale_vala_args,
  c_args: gale_c_args,
)
