unit uWinUtils;

// Thin wrappers around Win32 used by both the UI thread and the worker.

interface

uses
  Winapi.Windows;

const
  // dwExtraInfo marker for our own synthetic input.
  LS_INPUT_TAG = $4C535749; // "LSWI"

  // STICKYKEYS.dwFlags bits behind the "press Shift five times" prompt.
  SKF_HOTKEYACTIVE = $00000004;
  SKF_CONFIRMHOTKEY = $00000008;
  STICKY_KEYS_HOTKEY_FLAGS = SKF_HOTKEYACTIVE or SKF_CONFIRMHOTKEY;

function GetFocusedWindow: HWND;
function GetWindowProcessPath(Wnd: HWND): string;
function GetWindowProcessFileName(Wnd: HWND): string;
function GetWindowClassName(Wnd: HWND): string;
function IsWindowHung(Wnd: HWND): Boolean;
function IsNativePasswordEdit(Wnd: HWND): Boolean;

// True when the window belongs to a process with a higher integrity level
// (typically "Run as administrator").  UIPI silently drops SendInput there.
function IsWindowProcessElevatedAboveUs(Wnd: HWND): Boolean;

// True for exclusive/borderless full-screen applications, games and
// presentation mode.
function IsFullscreenAppActive: Boolean;

function GetExecutableVersion: string;

// Sticky Keys flags.  WriteStickyKeysFlags changes the current session only
// (no SPIF_UPDATEINIFILE), so the user profile is never modified and a
// crash is undone by the next logon.
function ReadStickyKeysFlags(out Flags: DWORD): Boolean;
function WriteStickyKeysFlags(Flags: DWORD): Boolean;

// "To turn off Caps Lock: press the SHIFT key" is enabled.  A second Caps
// Lock press then does not turn it off.
function IsCapsLockOffByShift: Boolean;
// Reads the toggle state from the foreground input queue.  The hidden
// LayoutSwitcher window has its own queue, whose GetKeyState value can stay
// stale after switching users, locking the session or resuming from sleep.
function GetCapsLockState: Boolean;

function SendChord(ModifierVK, VK: Word): Boolean;
function SendBackspaces(Count: Integer): Boolean;
function TypeUnicodeText(const Value: string): Boolean;
// Submit all events in one SendInput call after the final input/focus check.
function BuildCorrectionInputs(DeleteCount: Integer; const Value: string;
  CapsOffKey: Word; MoveLeft: Integer): TArray<TInput>;
function AreModifiersPhysicallyDown: Boolean;
// Press and release one key; marked as our own input.
function SendKeyTap(VK: Word): Boolean;
// The same key Count times (template {cursor}: Left arrows).
function SendKeyRepeat(VK: Word; Count: Integer): Boolean;

implementation

uses
  Winapi.MultiMon,
  System.SysUtils, System.Character;

const
  PROCESS_QUERY_LIMITED_INFORMATION = $1000;
  TOKEN_INTEGRITY_LEVEL_CLASS = 25; // TokenIntegrityLevel
  QUNS_BUSY = 2;
  QUNS_RUNNING_D3D_FULL_SCREEN = 3;
  QUNS_PRESENTATION_MODE = 4;

type
  TLSGUIThreadInfo = record
    cbSize: DWORD;
    flags: DWORD;
    hwndActive: HWND;
    hwndFocus: HWND;
    hwndCapture: HWND;
    hwndMenuOwner: HWND;
    hwndMoveSize: HWND;
    hwndCaret: HWND;
    rcCaret: TRect;
  end;

  TLSStickyKeys = record
    cbSize: UINT;
    dwFlags: DWORD;
  end;

  TLSTokenMandatoryLabel = record
    Sid: PSID;
    Attributes: DWORD;
  end;
  PLSTokenMandatoryLabel = ^TLSTokenMandatoryLabel;

function LSIsHungAppWindow(Wnd: HWND): BOOL; stdcall;
  external user32 name 'IsHungAppWindow';
function LSGetGUIThreadInfo(ThreadID: DWORD; var Info: TLSGUIThreadInfo): BOOL;
  stdcall; external user32 name 'GetGUIThreadInfo';
function LSQueryFullProcessImageName(Process: THandle; Flags: DWORD;
  ExeName: PWideChar; var Size: DWORD): BOOL; stdcall;
  external kernel32 name 'QueryFullProcessImageNameW';
function LSGetShellWindow: HWND; stdcall;
  external user32 name 'GetShellWindow';
function LSSHQueryUserNotificationState(out State: Integer): HRESULT; stdcall;
  external 'shell32.dll' name 'SHQueryUserNotificationState';

function GetFocusedWindow: HWND;
var
  Foreground: HWND;
  Info: TLSGUIThreadInfo;
begin
  Foreground := GetForegroundWindow;
  if Foreground = 0 then
    Exit(0);
  FillChar(Info, SizeOf(Info), 0);
  Info.cbSize := SizeOf(Info);
  if LSGetGUIThreadInfo(GetWindowThreadProcessId(Foreground, nil), Info) and
     (Info.hwndFocus <> 0) then
    Result := Info.hwndFocus
  else
    Result := Foreground;
end;

function OpenWindowProcess(Wnd: HWND): THandle;
var
  ProcessID: DWORD;
begin
  Result := 0;
  if Wnd = 0 then
    Exit;
  ProcessID := 0;
  GetWindowThreadProcessId(Wnd, @ProcessID);
  if ProcessID = 0 then
    Exit;
  Result := OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION, False, ProcessID);
end;

function GetWindowProcessPath(Wnd: HWND): string;
var
  Process: THandle;
  Size: DWORD;
  Buffer: array[0..MAX_PATH * 2] of WideChar;
begin
  Result := '';
  Process := OpenWindowProcess(Wnd);
  if Process = 0 then
    Exit;
  try
    Size := Length(Buffer);
    if LSQueryFullProcessImageName(Process, 0, @Buffer[0], Size) then
      SetString(Result, PWideChar(@Buffer[0]), Size);
  finally
    CloseHandle(Process);
  end;
end;

function GetWindowProcessFileName(Wnd: HWND): string;
begin
  Result := ExtractFileName(GetWindowProcessPath(Wnd));
end;

function GetWindowClassName(Wnd: HWND): string;
var
  Buffer: array[0..255] of Char;
  Len: Integer;
begin
  Result := '';
  if Wnd = 0 then
    Exit;
  Len := GetClassName(Wnd, Buffer, Length(Buffer));
  if Len > 0 then
    SetString(Result, PChar(@Buffer[0]), Len);
end;

function IsWindowHung(Wnd: HWND): Boolean;
begin
  Result := (Wnd <> 0) and LSIsHungAppWindow(Wnd);
end;

function IsNativePasswordEdit(Wnd: HWND): Boolean;
var
  ClassText: string;
begin
  Result := False;
  if Wnd = 0 then
    Exit;
  ClassText := LowerCase(GetWindowClassName(Wnd));
  if (Pos('edit', ClassText) = 0) and (Pos('tmemo', ClassText) = 0) then
    Exit;
  Result := (GetWindowLongPtr(Wnd, GWL_STYLE) and ES_PASSWORD) <> 0;
end;

function GetTokenIntegrityLevel(Token: THandle; out Level: DWORD): Boolean;
var
  Size: DWORD;
  Buffer: array of Byte;
  LabelPtr: PLSTokenMandatoryLabel;
  SubAuthorityCount: PUCHAR;
begin
  Result := False;
  Level := 0;
  Size := 0;
  GetTokenInformation(Token, TTokenInformationClass(TOKEN_INTEGRITY_LEVEL_CLASS),
    nil, 0, Size);
  if Size = 0 then
    Exit;
  SetLength(Buffer, Size);
  if not GetTokenInformation(Token,
       TTokenInformationClass(TOKEN_INTEGRITY_LEVEL_CLASS), @Buffer[0], Size,
       Size) then
    Exit;
  LabelPtr := PLSTokenMandatoryLabel(@Buffer[0]);
  SubAuthorityCount := GetSidSubAuthorityCount(LabelPtr^.Sid);
  if (SubAuthorityCount = nil) or (SubAuthorityCount^ = 0) then
    Exit;
  Level := GetSidSubAuthority(LabelPtr^.Sid, SubAuthorityCount^ - 1)^;
  Result := True;
end;

function GetOwnIntegrityLevel: DWORD;
var
  Token: THandle;
begin
  Result := 0;
  if OpenProcessToken(GetCurrentProcess, TOKEN_QUERY, Token) then
  try
    GetTokenIntegrityLevel(Token, Result);
  finally
    CloseHandle(Token);
  end;
end;

function IsWindowProcessElevatedAboveUs(Wnd: HWND): Boolean;
var
  Process, Token: THandle;
  TargetLevel: DWORD;
begin
  Result := False;
  Process := OpenWindowProcess(Wnd);
  if Process = 0 then
    Exit;
  try
    if not OpenProcessToken(Process, TOKEN_QUERY, Token) then
    begin
      // A medium-integrity process cannot open the token of an elevated one.
      Result := GetLastError = ERROR_ACCESS_DENIED;
      Exit;
    end;
    try
      if GetTokenIntegrityLevel(Token, TargetLevel) then
        Result := TargetLevel > GetOwnIntegrityLevel;
    finally
      CloseHandle(Token);
    end;
  finally
    CloseHandle(Process);
  end;
end;

function IsShellWindow(Wnd: HWND): Boolean;
var
  ClassText: string;
begin
  ClassText := GetWindowClassName(Wnd);
  Result := (Wnd = LSGetShellWindow) or (Wnd = GetDesktopWindow) or
    SameText(ClassText, 'Progman') or SameText(ClassText, 'WorkerW') or
    SameText(ClassText, 'Shell_TrayWnd');
end;

function IsFullscreenAppActive: Boolean;
var
  State: Integer;
  Foreground: HWND;
  WindowRect: TRect;
  Monitor: HMONITOR;
  MonitorInfo: TMonitorInfo;
  Style: NativeInt;
begin
  Result := False;
  if Succeeded(LSSHQueryUserNotificationState(State)) and
     ((State = QUNS_BUSY) or (State = QUNS_RUNNING_D3D_FULL_SCREEN) or
      (State = QUNS_PRESENTATION_MODE)) then
    Exit(True);

  // Fallback for borderless windows the shell does not report.
  Foreground := GetForegroundWindow;
  if (Foreground = 0) or IsShellWindow(Foreground) then
    Exit;
  // Maximised windows with a custom title bar (VS Code, browsers) cover the
  // whole monitor when the taskbar auto-hides; they are not full-screen apps.
  if IsZoomed(Foreground) then
    Exit;
  Style := GetWindowLongPtr(Foreground, GWL_STYLE);
  if (Style and WS_CAPTION) = WS_CAPTION then
    Exit;
  if not GetWindowRect(Foreground, WindowRect) then
    Exit;
  Monitor := MonitorFromWindow(Foreground, MONITOR_DEFAULTTONULL);
  if Monitor = 0 then
    Exit;
  FillChar(MonitorInfo, SizeOf(MonitorInfo), 0);
  MonitorInfo.cbSize := SizeOf(MonitorInfo);
  if not GetMonitorInfo(Monitor, @MonitorInfo) then
    Exit;
  Result := (WindowRect.Left <= MonitorInfo.rcMonitor.Left) and
    (WindowRect.Top <= MonitorInfo.rcMonitor.Top) and
    (WindowRect.Right >= MonitorInfo.rcMonitor.Right) and
    (WindowRect.Bottom >= MonitorInfo.rcMonitor.Bottom);
end;

function GetExecutableVersion: string;
var
  FileName: string;
  Handle, Size, Len: DWORD;
  Buffer: TBytes;
  Info: PVSFixedFileInfo;
begin
  Result := '';
  FileName := ParamStr(0);
  Size := GetFileVersionInfoSize(PChar(FileName), Handle);
  if Size = 0 then
    Exit;
  SetLength(Buffer, Size);
  if not GetFileVersionInfo(PChar(FileName), 0, Size, @Buffer[0]) then
    Exit;
  if not VerQueryValue(@Buffer[0], '\', Pointer(Info), Len) or (Info = nil) then
    Exit;
  Result := Format('%d.%d.%d.%d', [HiWord(Info^.dwFileVersionMS),
    LoWord(Info^.dwFileVersionMS), HiWord(Info^.dwFileVersionLS),
    LoWord(Info^.dwFileVersionLS)]);
end;

function ReadStickyKeysFlags(out Flags: DWORD): Boolean;
var
  StickyKeys: TLSStickyKeys;
begin
  FillChar(StickyKeys, SizeOf(StickyKeys), 0);
  StickyKeys.cbSize := SizeOf(StickyKeys);
  Result := SystemParametersInfo(SPI_GETSTICKYKEYS, SizeOf(StickyKeys),
    @StickyKeys, 0);
  Flags := StickyKeys.dwFlags;
end;

function WriteStickyKeysFlags(Flags: DWORD): Boolean;
var
  StickyKeys: TLSStickyKeys;
begin
  StickyKeys.cbSize := SizeOf(StickyKeys);
  StickyKeys.dwFlags := Flags;
  Result := SystemParametersInfo(SPI_SETSTICKYKEYS, SizeOf(StickyKeys),
    @StickyKeys, 0);
end;

function IsCapsLockOffByShift: Boolean;
const
  KLF_SHIFTLOCK = $00010000;
var
  Key: HKEY;
  Value, Size, ValueType: DWORD;
begin
  Result := False;
  if RegOpenKeyEx(HKEY_CURRENT_USER, 'Keyboard Layout', 0, KEY_READ, Key) <> ERROR_SUCCESS then
    Exit;
  try
    Size := SizeOf(Value);
    if (RegQueryValueEx(Key, 'Attributes', nil, @ValueType, @Value, @Size) = ERROR_SUCCESS) and
       (ValueType = REG_DWORD) then
      Result := (Value and KLF_SHIFTLOCK) <> 0;
  finally
    RegCloseKey(Key);
  end;
end;

function GetCapsLockState: Boolean;
var
  Foreground: HWND;
  ForegroundThread, Mine: DWORD;
begin
  // Fallback for startup without a foreground window, or when attaching is
  // refused by Windows.
  Result := (GetKeyState(VK_CAPITAL) and 1) <> 0;
  Foreground := GetForegroundWindow;
  if Foreground = 0 then
    Exit;
  ForegroundThread := GetWindowThreadProcessId(Foreground, nil);
  Mine := GetCurrentThreadId;
  if (ForegroundThread = 0) or (ForegroundThread = Mine) then
    Exit;
  if not AttachThreadInput(Mine, ForegroundThread, True) then
    Exit;
  try
    Result := (GetKeyState(VK_CAPITAL) and 1) <> 0;
  finally
    AttachThreadInput(Mine, ForegroundThread, False);
  end;
end;

function SendChord(ModifierVK, VK: Word): Boolean;
var
  Inputs: array[0..3] of TInput;
begin
  FillChar(Inputs, SizeOf(Inputs), 0);
  Inputs[0].Itype := INPUT_KEYBOARD;
  Inputs[0].ki.wVk := ModifierVK;
  Inputs[0].ki.dwExtraInfo := LS_INPUT_TAG;
  Inputs[1].Itype := INPUT_KEYBOARD;
  Inputs[1].ki.wVk := VK;
  Inputs[1].ki.dwExtraInfo := LS_INPUT_TAG;
  Inputs[2] := Inputs[1];
  Inputs[2].ki.dwFlags := KEYEVENTF_KEYUP;
  Inputs[3] := Inputs[0];
  Inputs[3].ki.dwFlags := KEYEVENTF_KEYUP;
  Result := SendInput(Length(Inputs), Inputs[0], SizeOf(TInput)) =
    UINT(Length(Inputs));
end;

function BuildCorrectionInputs(DeleteCount: Integer; const Value: string;
  CapsOffKey: Word; MoveLeft: Integer): TArray<TInput>;
var
  Inputs: TArray<TInput>;
  Count, I: Integer;

  procedure Tap(Key, Scan: Word; Flags: DWORD);
  begin
    Inputs[Count].Itype := INPUT_KEYBOARD;
    Inputs[Count].ki.wVk := Key;
    Inputs[Count].ki.wScan := Scan;
    Inputs[Count].ki.dwFlags := Flags;
    Inputs[Count].ki.dwExtraInfo := LS_INPUT_TAG;
    Inputs[Count + 1] := Inputs[Count];
    Inputs[Count + 1].ki.dwFlags := Flags or KEYEVENTF_KEYUP;
    Inc(Count, 2);
  end;

begin
  SetLength(Inputs, 2 * (DeleteCount + Length(Value) + Ord(CapsOffKey <> 0) + MoveLeft));
  Count := 0;
  for I := 1 to DeleteCount do
    Tap(VK_BACK, MapVirtualKey(VK_BACK, MAPVK_VK_TO_VSC), 0);
  // Keep the same line break, tab and UTF-16 semantics as TypeUnicodeText.
  for I := 1 to Length(Value) do
    case Value[I] of
      #9: Tap(VK_TAB, 0, 0);
      #13: Tap(VK_RETURN, 0, 0);
      #10:
        if (I = 1) or (Value[I - 1] <> #13) then
          Tap(VK_RETURN, 0, 0);
    else
      Tap(0, Ord(Value[I]), KEYEVENTF_UNICODE);
    end;
  if CapsOffKey <> 0 then
    Tap(CapsOffKey, 0, 0);
  for I := 1 to MoveLeft do
    Tap(VK_LEFT, MapVirtualKey(VK_LEFT, MAPVK_VK_TO_VSC), KEYEVENTF_EXTENDEDKEY);
  SetLength(Inputs, Count);
  Result := Inputs;
end;

function SendBackspaces(Count: Integer): Boolean;
const
  // Chromium/Electron editors can coalesce a batch of synthetic Backspace
  // events and process only the last one.  Let the target consume each key
  // before sending the next one, just as TypeUnicodeText does for characters.
  KEY_INTERVAL_MS = 8;
var
  Inputs: array[0..1] of TInput;
  Remaining: Integer;
begin
  Result := True;
  Remaining := Count;
  if Remaining > 0 then
    Sleep(KEY_INTERVAL_MS);
  while Remaining > 0 do
  begin
    FillChar(Inputs, SizeOf(Inputs), 0);
    Inputs[0].Itype := INPUT_KEYBOARD;
    Inputs[0].ki.wVk := VK_BACK;
    Inputs[0].ki.dwExtraInfo := LS_INPUT_TAG;
    Inputs[1] := Inputs[0];
    Inputs[1].ki.dwFlags := KEYEVENTF_KEYUP;
    if SendInput(2, Inputs[0], SizeOf(TInput)) <> 2 then
      Exit(False);
    Dec(Remaining);
    // Let the target consume the final Backspace as well before the caller
    // starts injecting replacement text.
    Sleep(KEY_INTERVAL_MS);
  end;
end;

function TypeUnicodeText(const Value: string): Boolean;
const
  // Some applications (Windows 11 Notepad, other WinUI/XAML input stacks)
  // read the character of a VK_PACKET key event when they process it, not
  // when it was queued.  A batch of KEYEVENTF_UNICODE events then turns into
  // the last character repeated ("дела" -> "аааа").  Each character is sent
  // separately and given time to be consumed.
  CHAR_INTERVAL_MS = 8;
var
  Inputs: array[0..3] of TInput;
  Index, Units, I, InputCount: Integer;
begin
  Result := True;
  Index := 1;
  while Index <= Length(Value) do
  begin
    // Line breaks and tabs as real keys: a VK_PACKET carriage return is not
    // a new line everywhere (templates with \n).
    if CharInSet(Value[Index], [#13, #10, #9]) then
    begin
      if Value[Index] = #9 then
        Result := SendKeyTap(VK_TAB)
      else
        Result := SendKeyTap(VK_RETURN);
      if not Result then
        Exit;
      if (Value[Index] = #13) and (Index < Length(Value)) and (Value[Index + 1] = #10) then
        Inc(Index);
      Inc(Index);
      if Index <= Length(Value) then
        Sleep(CHAR_INTERVAL_MS);
      Continue;
    end;
    // A surrogate pair is one character and goes in one call.
    Units := 1;
    if Value[Index].IsHighSurrogate and (Index < Length(Value)) and
       Value[Index + 1].IsLowSurrogate then
      Units := 2;
    FillChar(Inputs, SizeOf(Inputs), 0);
    for I := 0 to Units - 1 do
    begin
      Inputs[I * 2].Itype := INPUT_KEYBOARD;
      Inputs[I * 2].ki.wScan := Ord(Value[Index + I]);
      Inputs[I * 2].ki.dwFlags := KEYEVENTF_UNICODE;
      Inputs[I * 2].ki.dwExtraInfo := LS_INPUT_TAG;
      Inputs[I * 2 + 1] := Inputs[I * 2];
      Inputs[I * 2 + 1].ki.dwFlags := KEYEVENTF_UNICODE or KEYEVENTF_KEYUP;
    end;
    InputCount := Units * 2;
    if SendInput(InputCount, Inputs[0], SizeOf(TInput)) <> UINT(InputCount) then
      Exit(False);
    Inc(Index, Units);
    if Index <= Length(Value) then
      Sleep(CHAR_INTERVAL_MS);
  end;
end;

function SendKeyTap(VK: Word): Boolean;
var
  Inputs: array[0..1] of TInput;
begin
  FillChar(Inputs, SizeOf(Inputs), 0);
  Inputs[0].Itype := INPUT_KEYBOARD;
  Inputs[0].ki.wVk := VK;
  Inputs[0].ki.dwExtraInfo := LS_INPUT_TAG;
  Inputs[1] := Inputs[0];
  Inputs[1].ki.dwFlags := KEYEVENTF_KEYUP;
  Result := SendInput(2, Inputs[0], SizeOf(TInput)) = 2;
end;

function SendKeyRepeat(VK: Word; Count: Integer): Boolean;
var
  Inputs: array[0..1] of TInput;
  I: Integer;
begin
  // With a scan code and, for the arrows, the extended flag: applications
  // that read scan codes would take a bare Left for numpad 4.
  FillChar(Inputs, SizeOf(Inputs), 0);
  Inputs[0].Itype := INPUT_KEYBOARD;
  Inputs[0].ki.wVk := VK;
  Inputs[0].ki.wScan := MapVirtualKey(VK, MAPVK_VK_TO_VSC);
  if VK in [VK_LEFT, VK_RIGHT, VK_UP, VK_DOWN, VK_HOME, VK_END] then
    Inputs[0].ki.dwFlags := KEYEVENTF_EXTENDEDKEY;
  Inputs[0].ki.dwExtraInfo := LS_INPUT_TAG;
  Inputs[1] := Inputs[0];
  Inputs[1].ki.dwFlags := Inputs[0].ki.dwFlags or KEYEVENTF_KEYUP;
  Result := True;
  for I := 1 to Count do
  begin
    if SendInput(2, Inputs[0], SizeOf(TInput)) <> 2 then
      Exit(False);
    Sleep(2);
  end;
end;

function AreModifiersPhysicallyDown: Boolean;
begin
  Result := ((GetAsyncKeyState(VK_LSHIFT) and $8000) <> 0) or
    ((GetAsyncKeyState(VK_RSHIFT) and $8000) <> 0) or
    ((GetAsyncKeyState(VK_LCONTROL) and $8000) <> 0) or
    ((GetAsyncKeyState(VK_RCONTROL) and $8000) <> 0) or
    ((GetAsyncKeyState(VK_LMENU) and $8000) <> 0) or
    ((GetAsyncKeyState(VK_RMENU) and $8000) <> 0) or
    ((GetAsyncKeyState(VK_LWIN) and $8000) <> 0) or
    ((GetAsyncKeyState(VK_RWIN) and $8000) <> 0);
end;

end.
