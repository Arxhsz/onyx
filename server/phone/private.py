"""Files that only this PC's user may read: not the accounts that run the model's commands in Folder mode.
The permissions are there from the moment a file is created, before anything is written into it."""
import ctypes, hashlib, msvcrt, os, time
from ctypes import wintypes as w

adv, kernel = ctypes.WinDLL("advapi32", use_last_error=True), ctypes.WinDLL("kernel32", use_last_error=True)
kernel.CreateFileW.restype = w.HANDLE
kernel.CreateFileW.argtypes = [w.LPCWSTR, w.DWORD, w.DWORD, ctypes.c_void_p, w.DWORD, w.DWORD, w.HANDLE]
kernel.LocalFree.argtypes = [ctypes.c_void_p]
SANDBOX = "CodexSandboxUsers"


class Attributes(ctypes.Structure):
    _fields_ = [("size", w.DWORD), ("descriptor", ctypes.c_void_p), ("inherit", w.BOOL)]


def sid(account):
    """The account's id as text, or None when this PC does not have the account."""
    raw, size, domain, length, kind = ctypes.create_string_buffer(256), w.DWORD(256), ctypes.create_unicode_buffer(256), w.DWORD(256), w.DWORD()
    if not adv.LookupAccountNameW(None, account, raw, ctypes.byref(size), domain, ctypes.byref(length), ctypes.byref(kind)):
        if ctypes.get_last_error() == 1332:  # no such account
            return None
        raise ctypes.WinError(ctypes.get_last_error())
    text = w.LPWSTR()
    if not adv.ConvertSidToStringSidW(raw, ctypes.byref(text)):
        raise ctypes.WinError(ctypes.get_last_error())
    try:
        return text.value
    finally:
        kernel.LocalFree(ctypes.cast(text, ctypes.c_void_p))


def rules():
    """Sandbox accounts: nothing. System, administrators and the user: everything. Nothing comes from the folder."""
    me, sandbox = sid(os.environ["USERDOMAIN"] + "\\" + os.environ["USERNAME"]), sid(SANDBOX)
    if not me:
        raise OSError("the user's account was not found")
    return "D:P" + (f"(D;;FA;;;{sandbox})" if sandbox else "") + f"(A;;FA;;;SY)(A;;FA;;;BA)(A;;FA;;;{me})"


def write(path, text):
    new, descriptor = path + ".new", ctypes.c_void_p()
    if not adv.ConvertStringSecurityDescriptorToSecurityDescriptorW(rules(), 1, ctypes.byref(descriptor), None):
        raise ctypes.WinError(ctypes.get_last_error())
    try:
        if os.path.exists(new):  # left over from a crash; only a file that is new gets the permissions
            os.remove(new)
        handle = kernel.CreateFileW(new, 0x40000000, 0, ctypes.byref(Attributes(ctypes.sizeof(Attributes), descriptor, False)), 1, 0x80, None)
        if handle == w.HANDLE(-1).value:
            raise ctypes.WinError(ctypes.get_last_error())
    finally:
        kernel.LocalFree(descriptor)
    with os.fdopen(msvcrt.open_osfhandle(handle, 0), "w", encoding="utf-8") as f:
        f.write(text)
    for attempt in range(20):
        try:
            return os.replace(new, path)  # keeps the permissions of the new file
        except PermissionError:  # somebody is reading the old one right now
            if attempt == 19:
                raise
            time.sleep(.05)


def pass_hash(passcode, salt):
    return hashlib.scrypt(passcode.encode(), salt=bytes.fromhex(salt), n=2**14, r=8, p=1).hex()


MARKS = {0x2062: None, 0x2063: None}  # the invisible signs around pasted text; titles go without them
