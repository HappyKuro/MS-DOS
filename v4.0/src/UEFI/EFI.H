/*
 *	EFI.H - the parts of the UEFI interface that the MS-DOS loader uses
 *
 *	Names and layouts follow the UEFI and PI specifications.
 */

typedef unsigned char		UINT8;
typedef unsigned short		UINT16;
typedef unsigned int		UINT32;
typedef unsigned __int64	UINT64;
typedef __int64			INT64;
typedef int			INT32;
typedef UINT64			UINTN;
typedef UINT16			CHAR16;
typedef UINT8			BOOLEAN;
typedef void			*EFI_HANDLE;
typedef void			*EFI_EVENT;
typedef UINTN			EFI_STATUS;

#define EFI_ERROR(s)		((INT64)(s) < 0)
#define EFI_SUCCESS		0
#define EFI_ERR(n)		(0x8000000000000000ULL | (n))
#define EFI_NOT_READY		EFI_ERR(6)

typedef struct { UINT32 a; UINT16 b, c; UINT8 d[8]; } EFI_GUID;

typedef struct { UINT64 Signature; UINT32 Revision, HeaderSize, CRC32, Reserved; } EFI_TABLE_HEADER;

typedef struct { UINT8 Type, SubType, Length[2]; } EFI_DEVICE_PATH;

/* console */
typedef struct { UINT16 ScanCode; CHAR16 UnicodeChar; } EFI_INPUT_KEY;
typedef struct EFI_TEXT_IN {
	EFI_STATUS	(*Reset)(struct EFI_TEXT_IN *, BOOLEAN);
	EFI_STATUS	(*ReadKeyStroke)(struct EFI_TEXT_IN *, EFI_INPUT_KEY *);
	EFI_EVENT	WaitForKey;
} EFI_TEXT_IN;

typedef struct { UINT32 KeyShiftState; UINT8 KeyToggleState; } EFI_KEY_STATE;
typedef struct { EFI_INPUT_KEY Key; EFI_KEY_STATE KeyState; } EFI_KEY_DATA;
typedef struct EFI_TEXT_IN_EX {
	EFI_STATUS	(*Reset)(struct EFI_TEXT_IN_EX *, BOOLEAN);
	EFI_STATUS	(*ReadKeyStrokeEx)(struct EFI_TEXT_IN_EX *, EFI_KEY_DATA *);
	EFI_EVENT	WaitForKeyEx;
	EFI_STATUS	(*SetState)(struct EFI_TEXT_IN_EX *, UINT8 *);
	void		*RegisterKeyNotify, *UnregisterKeyNotify;
} EFI_TEXT_IN_EX;
#define EFI_SHIFT_STATE_VALID	0x80000000
#define EFI_RIGHT_SHIFT		0x01
#define EFI_LEFT_SHIFT		0x02
#define EFI_RIGHT_CONTROL	0x04
#define EFI_LEFT_CONTROL	0x08
#define EFI_RIGHT_ALT		0x10
#define EFI_LEFT_ALT		0x20
#define EFI_TOGGLE_STATE_VALID	0x80
#define EFI_SCROLL_LOCK		0x01
#define EFI_NUM_LOCK		0x02
#define EFI_CAPS_LOCK		0x04

typedef struct EFI_TEXT_OUT {
	EFI_STATUS	(*Reset)(struct EFI_TEXT_OUT *, BOOLEAN);
	EFI_STATUS	(*OutputString)(struct EFI_TEXT_OUT *, const CHAR16 *);
	void		*TestString, *QueryMode, *SetMode, *SetAttribute;
	EFI_STATUS	(*ClearScreen)(struct EFI_TEXT_OUT *);
	void		*SetCursorPosition;
	EFI_STATUS	(*EnableCursor)(struct EFI_TEXT_OUT *, BOOLEAN);
	void		*Mode;
} EFI_TEXT_OUT;

/* graphics */
typedef struct { UINT32 Version, Width, Height, PixelFormat, Mask[4], PixelsPerScanLine; } EFI_GRAPHICS_INFO;
typedef struct {
	UINT32			MaxMode, Mode;
	EFI_GRAPHICS_INFO	*Info;
	UINTN			SizeOfInfo;
	UINT64			FrameBufferBase;
	UINTN			FrameBufferSize;
} EFI_GRAPHICS_MODE;
typedef struct EFI_GRAPHICS {
	EFI_STATUS	(*QueryMode)(struct EFI_GRAPHICS *, UINT32, UINTN *, EFI_GRAPHICS_INFO **);
	EFI_STATUS	(*SetMode)(struct EFI_GRAPHICS *, UINT32);
	EFI_STATUS	(*Blt)(struct EFI_GRAPHICS *, UINT32 *, UINT32 op, UINTN sx, UINTN sy,
				UINTN dx, UINTN dy, UINTN w, UINTN h, UINTN delta);
	EFI_GRAPHICS_MODE *Mode;
} EFI_GRAPHICS;
#define EfiBltVideoFill		0
#define EfiBltBufferToVideo	2

/* mouse */
typedef struct { INT32 X, Y, Z; BOOLEAN Left, Right; } EFI_POINTER_STATE;
typedef struct EFI_POINTER {
	EFI_STATUS	(*Reset)(struct EFI_POINTER *, BOOLEAN);
	EFI_STATUS	(*GetState)(struct EFI_POINTER *, EFI_POINTER_STATE *);
	EFI_EVENT	WaitForInput;
	struct { UINT64 ResolutionX, ResolutionY, ResolutionZ; BOOLEAN Left, Right; } *Mode;
} EFI_POINTER;

/* disks */
typedef struct {
	UINT32	MediaId;
	BOOLEAN	RemovableMedia, MediaPresent, LogicalPartition, ReadOnly, WriteCaching;
	UINT32	BlockSize, IoAlign;
	UINT64	LastBlock;
} EFI_BLOCK_IO_MEDIA;
typedef struct EFI_BLOCK_IO {
	UINT64			Revision;
	EFI_BLOCK_IO_MEDIA	*Media;
	EFI_STATUS	(*Reset)(struct EFI_BLOCK_IO *, BOOLEAN);
	EFI_STATUS	(*ReadBlocks)(struct EFI_BLOCK_IO *, UINT32, UINT64, UINTN, void *);
	EFI_STATUS	(*WriteBlocks)(struct EFI_BLOCK_IO *, UINT32, UINT64, UINTN, const void *);
	EFI_STATUS	(*FlushBlocks)(struct EFI_BLOCK_IO *);
} EFI_BLOCK_IO;

/* files */
typedef struct EFI_FILE {
	UINT64		Revision;
	EFI_STATUS	(*Open)(struct EFI_FILE *, struct EFI_FILE **, const CHAR16 *, UINT64 mode, UINT64 attr);
	EFI_STATUS	(*Close)(struct EFI_FILE *);
	EFI_STATUS	(*Delete)(struct EFI_FILE *);
	EFI_STATUS	(*Read)(struct EFI_FILE *, UINTN *, void *);
	EFI_STATUS	(*Write)(struct EFI_FILE *, UINTN *, const void *);
	EFI_STATUS	(*GetPosition)(struct EFI_FILE *, UINT64 *);
	EFI_STATUS	(*SetPosition)(struct EFI_FILE *, UINT64);
	void		*GetInfo, *SetInfo;
	EFI_STATUS	(*Flush)(struct EFI_FILE *);
} EFI_FILE;
typedef struct EFI_FILE_SYSTEM {
	UINT64		Revision;
	EFI_STATUS	(*OpenVolume)(struct EFI_FILE_SYSTEM *, EFI_FILE **);
} EFI_FILE_SYSTEM;
#define EFI_FILE_READ		1ULL
#define EFI_FILE_WRITE		2ULL

typedef struct {
	UINT32		Revision;
	EFI_HANDLE	ParentHandle;
	void		*SystemTable;
	EFI_HANDLE	DeviceHandle;
	EFI_DEVICE_PATH	*FilePath;
	void		*Reserved;
	UINT32		LoadOptionsSize;
	void		*LoadOptions, *ImageBase;
	UINT64		ImageSize;
} EFI_LOADED_IMAGE;

/* the firmware's timer and interrupt controller drivers (PI specification) */
typedef struct EFI_TIMER {
	void		*RegisterHandler;
	EFI_STATUS	(*SetTimerPeriod)(struct EFI_TIMER *, UINT64);
	EFI_STATUS	(*GetTimerPeriod)(struct EFI_TIMER *, UINT64 *);
	EFI_STATUS	(*GenerateSoftInterrupt)(struct EFI_TIMER *);
} EFI_TIMER;
typedef struct EFI_LEGACY_8259 {
	void		*SetVectorBase, *GetMask, *SetMask;
	EFI_STATUS	(*SetMode)(struct EFI_LEGACY_8259 *, UINT32 mode, UINT16 *mask, UINT16 *edge);
	void		*GetVector, *EnableIrq, *DisableIrq, *GetInterruptLine, *EndOfInterrupt;
} EFI_LEGACY_8259;
#define Efi8259LegacyMode	0
#define Efi8259ProtectedMode	1

/* memory */
typedef struct { UINT32 Type, Pad; UINT64 PhysicalStart, VirtualStart, NumberOfPages, Attribute; } EFI_MEMORY_DESCRIPTOR;
#define EfiReservedMemoryType	0
#define EfiLoaderCode		1
#define EfiLoaderData		2
#define EfiBootServicesCode	3
#define EfiBootServicesData	4
#define EfiConventionalMemory	7
#define AllocateAnyPages	0
#define AllocateMaxAddress	1
#define AllocateAddress		2

typedef struct { UINT16 Year; UINT8 Month, Day, Hour, Minute, Second, Pad1; UINT32 Nanosecond; UINT16 TimeZone; UINT8 Daylight, Pad2; } EFI_TIME;

typedef struct {
	EFI_TABLE_HEADER Hdr;
	UINTN		(*RaiseTPL)(UINTN);
	void		(*RestoreTPL)(UINTN);
	EFI_STATUS	(*AllocatePages)(UINT32 how, UINT32 type, UINTN pages, UINT64 *addr);
	EFI_STATUS	(*FreePages)(UINT64, UINTN);
	EFI_STATUS	(*GetMemoryMap)(UINTN *size, EFI_MEMORY_DESCRIPTOR *, UINTN *key, UINTN *dsize, UINT32 *dver);
	EFI_STATUS	(*AllocatePool)(UINT32 type, UINTN size, void **);
	EFI_STATUS	(*FreePool)(void *);
	EFI_STATUS	(*CreateEvent)(UINT32 type, UINTN tpl, void *fn, void *ctx, EFI_EVENT *);
	EFI_STATUS	(*SetTimer)(EFI_EVENT, UINT32 how, UINT64 time);
	EFI_STATUS	(*WaitForEvent)(UINTN n, EFI_EVENT *, UINTN *index);
	EFI_STATUS	(*SignalEvent)(EFI_EVENT);
	EFI_STATUS	(*CloseEvent)(EFI_EVENT);
	EFI_STATUS	(*CheckEvent)(EFI_EVENT);
	void		*InstallProtocolInterface, *ReinstallProtocolInterface, *UninstallProtocolInterface;
	EFI_STATUS	(*HandleProtocol)(EFI_HANDLE, const EFI_GUID *, void **);
	void		*Reserved, *RegisterProtocolNotify, *LocateHandle, *LocateDevicePath, *InstallConfigurationTable;
	void		*LoadImage, *StartImage;
	EFI_STATUS	(*Exit)(EFI_HANDLE, EFI_STATUS, UINTN, CHAR16 *);
	void		*UnloadImage, *ExitBootServices, *GetNextMonotonicCount;
	EFI_STATUS	(*Stall)(UINTN microseconds);
	EFI_STATUS	(*SetWatchdogTimer)(UINTN, UINT64, UINTN, CHAR16 *);
	EFI_STATUS	(*ConnectController)(EFI_HANDLE, EFI_HANDLE *, EFI_DEVICE_PATH *, BOOLEAN);
	void		*DisconnectController, *OpenProtocol, *CloseProtocol, *OpenProtocolInformation;
	void		*ProtocolsPerHandle;
	EFI_STATUS	(*LocateHandleBuffer)(UINT32 how, const EFI_GUID *, void *, UINTN *n, EFI_HANDLE **);
	EFI_STATUS	(*LocateProtocol)(const EFI_GUID *, void *, void **);
} EFI_BOOT_SERVICES;
#define ByProtocol		2
#define EVT_TIMER		0x80000000
#define TimerCancel		0
#define TimerPeriodic		1
#define TimerRelative		2
#define TPL_APPLICATION		4
#define TPL_HIGH_LEVEL		31

typedef struct {
	EFI_TABLE_HEADER Hdr;
	EFI_STATUS	(*GetTime)(EFI_TIME *, void *);
	EFI_STATUS	(*SetTime)(EFI_TIME *);
	void		*GetWakeupTime, *SetWakeupTime, *SetVirtualAddressMap, *ConvertPointer;
	void		*GetVariable, *GetNextVariableName, *SetVariable, *GetNextHighMonotonicCount;
	void		(*ResetSystem)(UINT32 type, EFI_STATUS, UINTN, void *);
} EFI_RUNTIME_SERVICES;
#define EfiResetCold		0
#define EfiResetWarm		1

typedef struct { EFI_GUID VendorGuid; void *VendorTable; } EFI_CONFIGURATION_TABLE;

typedef struct {
	EFI_TABLE_HEADER Hdr;
	CHAR16			*FirmwareVendor;
	UINT32			FirmwareRevision;
	EFI_HANDLE		ConsoleInHandle;
	EFI_TEXT_IN		*ConIn;
	EFI_HANDLE		ConsoleOutHandle;
	EFI_TEXT_OUT		*ConOut;
	EFI_HANDLE		StandardErrorHandle;
	EFI_TEXT_OUT		*StdErr;
	EFI_RUNTIME_SERVICES	*RuntimeServices;
	EFI_BOOT_SERVICES	*BootServices;
	UINTN			NumberOfTableEntries;
	EFI_CONFIGURATION_TABLE	*ConfigurationTable;
} EFI_SYSTEM_TABLE;

#define GUID_LOADED_IMAGE	{0x5B1B31A1,0x9562,0x11D2,{0x8E,0x3F,0x00,0xA0,0xC9,0x69,0x72,0x3B}}
#define GUID_DEVICE_PATH	{0x09576E91,0x6D3F,0x11D2,{0x8E,0x39,0x00,0xA0,0xC9,0x69,0x72,0x3B}}
#define GUID_BLOCK_IO		{0x964E5B21,0x6459,0x11D2,{0x8E,0x39,0x00,0xA0,0xC9,0x69,0x72,0x3B}}
#define GUID_FILE_SYSTEM	{0x964E5B22,0x6459,0x11D2,{0x8E,0x39,0x00,0xA0,0xC9,0x69,0x72,0x3B}}
#define GUID_GRAPHICS		{0x9042A9DE,0x23DC,0x4A38,{0x96,0xFB,0x7A,0xDE,0xD0,0x80,0x51,0x6A}}
#define GUID_TEXT_IN_EX		{0xDD9E7534,0x7762,0x4698,{0x8C,0x14,0xF5,0x85,0x17,0xA6,0x25,0xAA}}
#define GUID_POINTER		{0x31878C87,0x0B75,0x11D5,{0x9A,0x4F,0x00,0x90,0x27,0x3F,0xC1,0x4D}}
#define GUID_USB_IO		{0x2B2F68D6,0x0CD2,0x44CF,{0x8E,0x8B,0xBB,0xA2,0x0B,0x1B,0x5B,0x75}}
#define GUID_TIMER		{0x26BACCB3,0x6F42,0x11D4,{0xBC,0xE7,0x00,0x80,0xC7,0x3C,0x88,0x81}}
#define GUID_ACPI_20		{0x8868E871,0xE4F1,0x11D3,{0xBC,0x22,0x00,0x80,0xC7,0x3C,0x88,0x81}}
#define GUID_LEGACY_8259	{0x38321DBA,0x4FE0,0x4E17,{0x8A,0xEC,0x41,0x30,0x55,0xEA,0xED,0xC1}}
