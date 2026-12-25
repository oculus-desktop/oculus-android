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
    # Declared here rather than in tests/: valac only takes sources from below the folder that builds them
    test('bridge', executable('test-bridge', common_sources,
            files('tests/BridgeTest.vala', 'src/bridge/Bridge.vala', 'src/bridge/CallerInfo.vala'),
            dependencies: common_deps, build_by_default: false))
endif
if get_option('app')
    # The window itself; exits 77 without a display
    test('ui', executable('test-ui', app_sources, files('tests/UiTest.vala'),
            dependencies: app_deps, include_directories: fdroid_include, build_by_default: false),
        env: ['FIXTURE_SCRIPTS=' + meson.project_source_root() / 'tests'], timeout: 300)
    subdir('data/app')
    subdir('service')
endif
