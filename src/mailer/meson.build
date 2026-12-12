mailer_sources = files(
  'main.vala',
)

mailer_dependencies = [
  config_dep,
  gee,
  gmime,
  webkit2gtk,
  engine_dep,
]

mailer = executable('gale-mailer',
  mailer_sources,
  dependencies: mailer_dependencies,
  vala_args: gale_vala_args,
  c_args: gale_c_args,
)
