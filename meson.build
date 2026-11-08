project('gala-plugin-vicinae', 'vala', 'c', version: '0.1.0', meson_version: '>= 0.59')

gala_dep = dependency('gala')
libmutter_dep = dependency('libmutter-18', version: ['>= 50', '< 51'])
mutter_deps = [
    libmutter_dep,
    dependency('mutter-mtk-18'),
    dependency('mutter-cogl-18'),
    dependency('mutter-clutter-18'),
]

add_project_arguments(
    ['--vapidir', meson.current_source_dir() / 'vapi',
     '--define', 'HAS_MUTTER47', '--define', 'HAS_MUTTER48',
     '--define', 'HAS_MUTTER49', '--define', 'HAS_MUTTER50'],
    language: 'vala',
)
add_project_arguments(['-DG_LOG_DOMAIN="gala-vicinae"', '-w'], language: 'c')

mutter_typelib_dir = libmutter_dep.get_variable('typelibdir')
plugins_dir = get_option('prefix') / get_option('libdir') / 'gala' / 'plugins'

shared_library(
    'gala-vicinae',
    files('src/Main.vala', 'src/WindowsService.vala', 'src/ClipboardService.vala'),
    dependencies: [
        gala_dep, mutter_deps,
        dependency('glib-2.0'), dependency('gobject-2.0'), dependency('gio-2.0'),
        dependency('json-glib-1.0'), dependency('gee-0.8'), dependency('gio-unix-2.0'),
    ],
    install: true,
    install_dir: plugins_dir,
    install_rpath: mutter_typelib_dir,
)
