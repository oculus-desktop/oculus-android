install_data('com.oculusdesktop.Android.desktop', install_dir: datadir / 'applications')
install_data('com.oculusdesktop.Android.metainfo.xml', install_dir: datadir / 'metainfo')
foreach size : ['16', '24', '32', '48', '64', '128']
    install_data('icons' / size + '.svg', rename: 'com.oculusdesktop.Android.svg',
        install_dir: datadir / 'icons' / 'hicolor' / '@0@x@0@'.format(size) / 'apps')
endforeach
