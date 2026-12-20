common_sources = files('common/Packages.vala')

if get_option('services')
    executable('oculus-android-bridge', common_sources, files('bridge/Main.vala', 'bridge/Bridge.vala', 'bridge/CallerInfo.vala'),
        dependencies: common_deps, install: true, install_dir: libexecdir)

    install_data(files('../waydroid/oculus_parental.py', '../waydroid/oculus_policy.py', '../waydroid/oculus_dns.py',
                       '../waydroid/oculus_apk.py'),
        install_dir: prefix / 'lib' / 'waydroid' / 'tools' / 'services')
    install_data(files('../waydroid/oculus_nvidia.py'), rename: 'oculus-android-nvidia', install_dir: libexecdir,
        install_mode: 'rwxr-xr-x')
endif

if get_option('app')
    fdroid_deps = common_deps + [
        dependency('json-glib-1.0'),
        dependency('libsoup-3.0'),
        dependency('libarchive'),
        meson.get_compiler('c').find_library('crypto'),
    ]
    fdroid_sources = common_sources + files('fdroid/Repo.vala', 'fdroid/jar.c')
    fdroid_include = include_directories('fdroid')
    test('fdroid', executable('test-fdroid', fdroid_sources, files('fdroid/FdroidTest.vala'),
            dependencies: fdroid_deps, include_directories: fdroid_include),
        env: ['FIXTURE_SCRIPTS=' + meson.project_source_root() / 'tests'])

    app_deps = fdroid_deps + [
        dependency('gtk4', version: '>=4.14'),
        dependency('granite-7', version: '>=7.6.0'),
    ]
    app_sources = fdroid_sources + files('app/Services.vala', 'app/MainWindow.vala', 'app/Store.vala')
    executable('com.oculusdesktop.Android', app_sources, files('app/Application.vala'),
        dependencies: app_deps, include_directories: fdroid_include, install: true)
    executable('screenshot-app', app_sources, files('app/Screenshot.vala'), dependencies: app_deps, include_directories: fdroid_include)
endif
