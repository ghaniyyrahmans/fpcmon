#define _GNU_SOURCE
#include <dlfcn.h>
#include <stdio.h>

typedef unsigned int guint;
typedef struct _GUsbInterface GUsbInterface;
typedef struct _GUsbDevice GUsbDevice;
typedef struct _GList GList;

typedef guint (*get_cb)(GUsbInterface *);
typedef GList *(*get_interfaces_cb)(GUsbDevice *);

static void *lib = NULL;
static get_cb real_subclass, real_protocol, real_class, real_number;
static get_interfaces_cb real_interfaces;
static guint (*real_release)(GUsbDevice *);

static void init(void) {
  if (lib) return;
  lib = dlopen("libgusb.so.2", RTLD_NOW | RTLD_LOCAL);
  if (!lib) { fprintf(stderr, "fpc-compat: dlopen libgusb failed: %s\n", dlerror()); return; }
  real_subclass = (get_cb)dlsym(lib, "g_usb_interface_get_subclass");
  real_protocol = (get_cb)dlsym(lib, "g_usb_interface_get_protocol");
  real_class = (get_cb)dlsym(lib, "g_usb_interface_get_class");
  real_number = (get_cb)dlsym(lib, "g_usb_interface_get_number");
  real_interfaces = (get_interfaces_cb)dlsym(lib, "g_usb_device_get_interfaces");
  real_release = (guint (*)(GUsbDevice *))dlsym(lib, "g_usb_device_get_release");
}

__attribute__((constructor)) static void init_shim(void) { init(); }

guint g_usb_interface_get_subclass(GUsbInterface *i) { init(); return real_subclass(i); }
guint g_usb_interface_get_protocol(GUsbInterface *i) { init(); return real_protocol(i); }
guint g_usb_interface_get_class(GUsbInterface *i) { init(); return real_class(i); }
guint g_usb_interface_get_number(GUsbInterface *i) { init(); return real_number(i); }
GList *g_usb_device_get_interfaces(GUsbDevice *d) { init(); return real_interfaces(d); }
guint g_usb_device_get_release(GUsbDevice *d) { init(); return real_release(d); }
