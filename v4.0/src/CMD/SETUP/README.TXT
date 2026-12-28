MS-DOS 4.0 SETUP AND THE NEW DRIVERS
====================================

SETUP
-----
Start the computer from the Setup disk. Setup installs MS-DOS on the first hard
disk:

  - An empty disk gets a partition (up to 2000 MB), the computer restarts, and
    the partition is formatted as drive C.
  - If drive C already holds files, they stay. CONFIG.SYS and AUTOEXEC.BAT are
    written again; the old ones become CONFIG.OLD and AUTOEXEC.OLD.
  - Setup never changes a disk that belongs to another system.

Setup finds out which drivers the computer can use. You can change that, the
date, the time, the country, the keyboard and the directory before the files are
copied. F1 explains each step, F3 leaves Setup. SETUP /B starts without colors.

On a computer with UEFI instead of a BIOS, see UEFI\UEFI.TXT in the source.


HIMEM.SYS - memory above 1 MB
-----------------------------
    DEVICE=C:\DOS\HIMEM.SYS [/HMAMIN=n] [/NUMHANDLES=n] [/INT15=n]

Gives the memory above 1 MB to programs that ask for it by the XMS rules, version
3.0. It must be the first line of CONFIG.SYS that has to do with memory. Needs a
386 or newer.

  /INT15=n       leaves n KB for RAMDRIVE /E, SMARTDRV and EMM386. They are older
                 than HIMEM.SYS and don't ask it for memory. Example:
                     DEVICE=C:\DOS\HIMEM.SYS /INT15=2048
                     DEVICE=C:\DOS\RAMDRIVE.SYS 1024 /E
  /HMAMIN=n      KB a program must ask for to get the first 64 KB above 1 MB
  /NUMHANDLES=n  how many pieces of memory there can be, 1 to 128 (32)

MEM then says that 0 bytes of extended memory are available, because HIMEM.SYS
has all of it. There are no upper memory blocks, and MS-DOS 4.0 itself stays
below 640 KB.


MOUSE.COM - mouse
-----------------
    MOUSE          loads the driver, 4 KB
    MOUSE OFF      removes it

For PS/2 mice and for Microsoft mice at COM1 and COM2. It draws the pointer on
text screens and in the usual CGA, EGA and VGA modes.


CDROM.SYS and MSCDEX.EXE - CD-ROM drives
----------------------------------------
    CONFIG.SYS:    DEVICE=C:\DOS\CDROM.SYS [/D:name] [/P:port]
                   LASTDRIVE=K
    AUTOEXEC.BAT:  MSCDEX [/D:name ...] [/L:letter]

CDROM.SYS works with up to 4 ATAPI (IDE) drives. MSCDEX gives them drive letters
and reads ISO 9660 and High Sierra discs; it also works with other CD-ROM
drivers. Long file names are cut to 8.3. Programs can play music CDs.


NTFS.EXE - disks that Windows formatted with NTFS
-------------------------------------------------
    CONFIG.SYS:    LASTDRIVE=K
    AUTOEXEC.BAT:  NTFS [/L:letter] [/Z:hours]

Gives every NTFS partition the next free drive letter. You can only read: open,
copy and run files. Nothing is ever written to these disks. Takes 43 KB.

  /Z:hours   NTFS stores times in UTC. /Z:1 adds an hour, /Z:-5 subtracts five.

  - Files that have a long name only get a short one, such as LONGF~2K.TXT.
  - Compressed and sparse files work. Files that are encrypted, packed with the
    COMPACT command of Windows 10 and later, or links can't be opened.
  - BitLocker disks can't be read.
  - If Windows is only "asleep" (hibernated, or shut down with Fast Startup), its
    last changes may be missing.


LIMITS
------
Tested in the Bochs emulator only, not on real computers. The NTFS driver has been
tested with disk images that 7-Zip reads the same way, not yet with a disk that
Windows formatted.
