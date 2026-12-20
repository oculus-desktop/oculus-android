unit = configuration_data()
unit.set('libexecdir', libexecdir)

configure_file(input: 'oculus-android-bridge.service.in', output: 'oculus-android-bridge.service', configuration: unit,
    install_dir: prefix / 'lib' / 'systemd' / 'user')
configure_file(input: 'com.oculusdesktop.AndroidBridge.service.in', output: 'com.oculusdesktop.AndroidBridge.service',
    configuration: unit, install_dir: datadir / 'dbus-1' / 'services')
configure_file(input: 'oculus-android-menu.service.in', output: 'oculus-android-menu.service', configuration: unit,
    install_dir: prefix / 'lib' / 'systemd' / 'user')
install_data('oculus-android-menu.path', install_dir: prefix / 'lib' / 'systemd' / 'user')
# Every account, without a preset: they do nothing unless Android has been turned off
foreach name : ['oculus-android-menu.path', 'oculus-android-menu.service']
    install_symlink(name, pointing_to: '..' / name, install_dir: prefix / 'lib' / 'systemd' / 'user' / 'default.target.wants')
endforeach
# binderfs for setup; nothing is mounted on a computer that never sets Android up
install_data('oculus-android-binderfs.path', install_dir: prefix / 'lib' / 'systemd' / 'system')
install_symlink('oculus-android-binderfs.path', pointing_to: '..' / 'oculus-android-binderfs.path',
    install_dir: prefix / 'lib' / 'systemd' / 'system' / 'paths.target.wants')
install_data('oculus-android-cleanup', install_dir: libexecdir, install_mode: 'rwxr-xr-x')
# NVIDIA rendering; does nothing without the app's Nvidia extension
install_data('oculus-android-venus.service', install_dir: prefix / 'lib' / 'systemd' / 'user')
install_data('10-oculus-nvidia.conf', install_dir: prefix / 'lib' / 'systemd' / 'system' / 'waydroid-container.service.d')
install_data('oculus-android-nvidia.tmpfiles', rename: 'oculus-android-nvidia.conf', install_dir: prefix / 'lib' / 'tmpfiles.d')
install_data('70-oculus-android-nvidia.rules', install_dir: prefix / 'lib' / 'udev' / 'rules.d')
install_data('oculus-android.cil', install_dir: datadir / 'oculus' / 'selinux')
# The app's own service stops and starts Waydroid's container (oculus-app-services)
# What the app's actions may read and write, and what only the image may do for them
offers = datadir / 'oculus-app-services'
install_data('oculus-android.writable', rename: 'oculus-android.ini', install_dir: offers / 'writable.d')
install_data('oculus-android.readable', rename: 'oculus-android.ini', install_dir: offers / 'readable.d')
configure_file(input: 'oculus-android.commands.in', output: 'oculus-android.ini', configuration: unit,
    install_dir: offers / 'commands.d')
install_data('oculus-android-init', install_dir: libexecdir, install_mode: 'rwxr-xr-x')
install_data('oculus-android.units', rename: 'oculus-android.ini', install_dir: datadir / 'oculus-app-services' / 'units.d')
install_data('oculus-android.tmpfiles', rename: 'oculus-android.conf', install_dir: prefix / 'lib' / 'tmpfiles.d')
