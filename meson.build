project('oculus-android', 'vala', 'c', version: '27.0', meson_version: '>= 0.61')

prefix = get_option('prefix')
libexecdir = prefix / get_option('libexecdir')
datadir = prefix / get_option('datadir')

valac = meson.get_compiler('vala')

add_project_arguments('-DG_LOG_DOMAIN="oculus-android"', language: 'c')

common_deps = [
    dependency('glib-2.0', version: '>=2.74'),
    dependency('gobject-2.0'),
    dependency('gio-2.0'),
    dependency('gio-unix-2.0'),
    valac.find_library('posix'),
]

if get_option('services')
    subdir('data')
endif
subdir('src')
if get_option('services')
    subdir('tests')
endif
if get_option('app')
    subdir('data/app')
    subdir('service')
endif
