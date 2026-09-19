#!/usr/bin/env python3
"""Set (and verify) the default app for a UTI via the native LaunchServices
API — no third-party tools. Usage: set-default-handler.py <uti> <bundle-id>"""
import ctypes, sys

uti       = sys.argv[1]
bundle_id = sys.argv[2]

cf = ctypes.CDLL("/System/Library/Frameworks/CoreFoundation.framework/CoreFoundation")
ls = ctypes.CDLL("/System/Library/Frameworks/CoreServices.framework/CoreServices")

kCFStringEncodingUTF8 = 0x08000100
kLSRolesAll = 0xFFFFFFFF

cf.CFStringCreateWithCString.restype  = ctypes.c_void_p
cf.CFStringCreateWithCString.argtypes = [ctypes.c_void_p, ctypes.c_char_p, ctypes.c_uint32]
cf.CFStringGetCString.restype  = ctypes.c_bool
cf.CFStringGetCString.argtypes = [ctypes.c_void_p, ctypes.c_char_p, ctypes.c_long, ctypes.c_uint32]
cf.CFRelease.argtypes = [ctypes.c_void_p]

ls.LSSetDefaultRoleHandlerForContentType.restype  = ctypes.c_int32
ls.LSSetDefaultRoleHandlerForContentType.argtypes = [ctypes.c_void_p, ctypes.c_uint32, ctypes.c_void_p]
ls.LSCopyDefaultRoleHandlerForContentType.restype  = ctypes.c_void_p
ls.LSCopyDefaultRoleHandlerForContentType.argtypes = [ctypes.c_void_p, ctypes.c_uint32]


def cfstr(s):
    return cf.CFStringCreateWithCString(None, s.encode("utf-8"), kCFStringEncodingUTF8)


def from_cfstr(ref):
    if not ref:
        return None
    buf = ctypes.create_string_buffer(2048)
    if cf.CFStringGetCString(ref, buf, 2048, kCFStringEncodingUTF8):
        return buf.value.decode("utf-8")
    return None


uti_ref = cfstr(uti)
status = ls.LSSetDefaultRoleHandlerForContentType(uti_ref, kLSRolesAll, cfstr(bundle_id))
cur = ls.LSCopyDefaultRoleHandlerForContentType(uti_ref, kLSRolesAll)
current = from_cfstr(cur)
if cur:
    cf.CFRelease(cur)

print("OSStatus from set:", status)
print("current default handler for %s: %s" % (uti, current))
ok = (status == 0) and (current or "").lower() == bundle_id.lower()
print("RESULT:", "OK" if ok else "NOT SET")
sys.exit(0 if ok else 1)
