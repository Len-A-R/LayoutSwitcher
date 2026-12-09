unit uImageOcr;

// Text in an image from the clipboard menu.  Three engines:
//   Windows OCR  - built into Windows 10/11, offline, the default;
//   Tesseract    - tesseract.exe installed by the user, offline, rus/eng;
//   AI service   - the vision model of the "Services" tab (cloud).
// The image stays in memory and is processed only after the user explicitly
// starts recognition from the clipboard menu.

interface

uses
  Winapi.Windows, Winapi.Messages, System.SysUtils, System.Classes, uAiExplain;

type
  TImageOcrRequest = record
    Engine: Integer;               // OCR_ENGINE_* in uSettings
    AiConfig: TAiConfig;
    PromptLanguage: string;        // AI: the language named in the prompt
    WindowsLanguage: string;       // '' = the languages of the user profile
    TesseractExe: string;
    TesseractLanguages: string;    // 'rus+eng'
  end;

  TImageOcrThread = class(TThread)
  private
    FRequest: TImageOcrRequest;
    FMimeType: string;
    FImageData: TBytes;
    procedure RunAi;
    procedure RunWindows;
    procedure RunTesseract;
  protected
    procedure Execute; override;
  public
    Sequence: Cardinal;
    Text: string;
    ErrorCode: string;
    ErrorText: string;
    ElapsedMS: Cardinal;
    Success: Boolean;
    constructor Create(const Request: TImageOcrRequest; const MimeType: string;
      const ImageData: TBytes; ASequence: Cardinal);
  end;

  TOcrLanguage = record
    Tag: string;                   // BCP-47: 'ru', 'en-US'
    Name: string;
  end;

  TTesseractStatus = record
    Exe: string;                   // '' = not found
    Missing: TArray<string>;       // languages without .traineddata
    DataDir: string;               // --tessdata-dir to pass ('' = its own)
    function Ready: Boolean;
  end;

  TTesseractSetupKind = (tskLanguages, tskInstaller);

  // Downloads the missing .traineddata files into TesseractDataDir, or the
  // installer of Tesseract for Windows (UB Mannheim build) and runs it,
  // waiting until it is closed.  Posts ProgressMsg (LParam = percent or -1)
  // and DoneMsg (WParam = 1 on success, LParam = PChar error to StrDispose).
  TTesseractSetupThread = class(TThread)
  private
    FKind: TTesseractSetupKind;
    FLanguages: TArray<string>;
    FNotifyWnd: HWND;
    FProgressMsg, FDoneMsg: UINT;
    FLastReport: Cardinal;
    FError: string;
    procedure ReceiveData(const Sender: TObject; ContentLength, ReadCount: Int64;
      var Abort: Boolean);
    procedure Download(const Url, FileName: string);
    procedure DownloadLanguages;
    procedure DownloadAndRunInstaller;
  protected
    procedure Execute; override;
  public
    constructor Create(Kind: TTesseractSetupKind; const Languages: TArray<string>;
      NotifyWnd: HWND; ProgressMsg, DoneMsg: UINT);
  end;

function OcrEngineName(Engine: Integer; const AiTitle: string): string;
function WindowsOcrSupported: Boolean;
// The recognizer languages installed in Windows (Settings > Time & language).
function WindowsOcrLanguages: TArray<TOcrLanguage>;

// Languages in the setting: 'rus+eng' -> ['rus', 'eng'].
function SplitTesseractLanguages(const Languages: string): TArray<string>;
// tesseract.exe: the configured path when it exists, else the usual places.
function FindTesseract(const Configured: string): string;
// Where LayoutSwitcher keeps downloaded .traineddata files.
function TesseractDataDir: string;
function TesseractStatus(const Configured, Languages: string): TTesseractStatus;
function TesseractDownloadSizeMB(const Languages: TArray<string>): Integer;

implementation

uses
  System.IOUtils, System.Math, System.Net.HttpClient, System.Net.URLClient, System.NetConsts, System.JSON,
  System.Win.ComObj, Winapi.ActiveX, Winapi.ShellAPI, Winapi.Wincodec, Winapi.WinRT, Winapi.CommonTypes,
  Winapi.Foundation, Winapi.Globalization, Winapi.Storage.Streams, Winapi.GraphicsRT,
  Winapi.Media, uSettings, uLocale, uDiagnostics;

const
  TESSDATA_URL = 'https://github.com/tesseract-ocr/tessdata_best/raw/main/%s.traineddata';
  TESSERACT_RELEASES_API = 'https://api.github.com/repos/UB-Mannheim/tesseract/releases/latest';
  TESSERACT_TIMEOUT_MS = 60000;
  WINDOWS_OCR_TIMEOUT_MS = 30000;

type
  IBufferByteAccess = interface(IUnknown)
    ['{905A0FEF-BC53-11DF-8C49-001E4FC686DA}']
    function Buffer(out Value: PByte): HRESULT; stdcall;
  end;

{ HSTRING }

function MakeHString(const S: string): HSTRING;
begin
  Result := 0;
  OleCheck(WindowsCreateString(PChar(S), Length(S), Result));
end;

function TakeHString(H: HSTRING): string;
var
  Len: Cardinal;
  P: PCWSTR;
begin
  Result := '';
  if H = 0 then
    Exit;
  P := WindowsGetStringRawBuffer(H, @Len);
  SetString(Result, P, Len);
  WindowsDeleteString(H);
end;

function WaitAsync(const Operation: IInterface; TimeoutMS: Cardinal): Boolean;
var
  Info: IAsyncInfo;
  Started: Cardinal;
begin
  if not Supports(Operation, IAsyncInfo, Info) then
    Exit(False);
  Started := GetTickCount;
  while Info.Status = AsyncStatus.Started do
  begin
    if GetTickCount - Started > TimeoutMS then
    begin
      Info.Cancel;
      Exit(False);
    end;
    Sleep(15);
  end;
  Result := Info.Status = AsyncStatus.Completed;
  if not Result and (Info.ErrorCode <> S_OK) then
    raise EOleSysError.Create(SysErrorMessage(Cardinal(Info.ErrorCode)), Info.ErrorCode, 0);
end;

function OcrEngineName(Engine: Integer; const AiTitle: string): string;
begin
  case Engine of
    OCR_ENGINE_TESSERACT: Result := 'Tesseract';
    OCR_ENGINE_AI: Result := AiTitle;
  else
    Result := 'Windows OCR';
  end;
end;

{ Windows OCR }

function WindowsOcrSupported: Boolean;
begin
  // Windows.Media.Ocr appeared in Windows 10.
  Result := TOSVersion.Check(10);
end;

function WindowsOcrLanguages: TArray<TOcrLanguage>;
var
  List: IVectorView_1__ILanguage;
  Lang: ILanguage;
  Item: TOcrLanguage;
  I: Integer;
begin
  Result := nil;
  if not WindowsOcrSupported then
    Exit;
  try
    List := TOcr_OcrEngine.AvailableRecognizerLanguages;
    for I := 0 to Integer(List.Size) - 1 do
    begin
      Lang := List.GetAt(I);
      Item.Tag := TakeHString(Lang.LanguageTag);
      Item.Name := TakeHString(Lang.DisplayName);
      Result := Result + [Item];
    end;
  except
    on E: Exception do
      DiagnosticsLogFmt('ocr.windows_languages error="%s"', [E.Message]);
  end;
end;

// Light text on a dark background (dark themes, terminals) is read much
// worse: such a picture becomes dark text on a light background.
procedure InvertDarkBackground(var Pixels: TBytes);
var
  I: NativeInt;
  Sum: Int64;
begin
  if Length(Pixels) = 0 then
    Exit;
  Sum := 0;
  for I := 0 to High(Pixels) do
    Inc(Sum, Pixels[I]);
  if Sum div Length(Pixels) >= 110 then
    Exit;
  for I := 0 to High(Pixels) do
    Pixels[I] := 255 - Pixels[I];
end;

// PNG/JPEG -> 8-bit gray pixels.  Small screenshots are enlarged: Windows OCR
// misses text lower than about 20 pixels.
procedure DecodeGray(const Data: TBytes; MaxDimension: Cardinal; out Pixels: TBytes;
  out Width, Height: Cardinal);
var
  Factory: IWICImagingFactory;
  Stream: IWICStream;
  Decoder: IWICBitmapDecoder;
  Frame: IWICBitmapFrameDecode;
  Source: IWICBitmapSource;
  Scaler: IWICBitmapScaler;
  Converter: IWICFormatConverter;
  W, H, NewW, NewH: Cardinal;
  Scale: Double;
begin
  OleCheck(CoCreateInstance(CLSID_WICImagingFactory, nil, CLSCTX_INPROC_SERVER,
    IWICImagingFactory, Factory));
  OleCheck(Factory.CreateStream(Stream));
  OleCheck(Stream.InitializeFromMemory(@Data[0], Length(Data)));
  OleCheck(Factory.CreateDecoderFromStream(Stream, GUID_NULL,
    WICDecodeMetadataCacheOnDemand, Decoder));
  OleCheck(Decoder.GetFrame(0, Frame));
  OleCheck(Frame.GetSize(W, H));
  if (W = 0) or (H = 0) then
    raise Exception.Create('empty image');
  Scale := 1;
  if Max(W, H) < 1600 then
    Scale := 2;
  if Max(W, H) * Scale > MaxDimension then
    Scale := MaxDimension / Max(W, H);
  NewW := Max(1, Round(W * Scale));
  NewH := Max(1, Round(H * Scale));
  Source := Frame;
  if (NewW <> W) or (NewH <> H) then
  begin
    OleCheck(Factory.CreateBitmapScaler(Scaler));
    OleCheck(Scaler.Initialize(Frame, NewW, NewH, WICBitmapInterpolationModeFant));
    Source := Scaler;
  end;
  OleCheck(Factory.CreateFormatConverter(Converter));
  OleCheck(Converter.Initialize(Source, GUID_WICPixelFormat8bppGray,
    WICBitmapDitherTypeNone, nil, 0, WICBitmapPaletteTypeCustom));
  Width := NewW;
  Height := NewH;
  SetLength(Pixels, NativeInt(Width) * NativeInt(Height));
  OleCheck(Converter.CopyPixels(nil, Width, Length(Pixels), @Pixels[0]));
  InvertDarkBackground(Pixels);
end;

function CyrillicShare(const Text: string): Double;
var
  C: Char;
  Cyrillic, Latin: Integer;
begin
  Cyrillic := 0;
  Latin := 0;
  for C in Text do
    case C of
      #$0400..#$04FF: Inc(Cyrillic);
      'A'..'Z', 'a'..'z': Inc(Latin);
    end;
  if Cyrillic + Latin = 0 then
    Result := 0.5
  else
    Result := Cyrillic / (Cyrillic + Latin);
end;

function CreateOcrEngine(const Tag: string): Ocr_IOcrEngine;
var
  H: HSTRING;
  Lang: ILanguage;
begin
  Result := nil;
  H := MakeHString(Tag);
  try
    Lang := TLanguage.CreateLanguage(H);
  finally
    WindowsDeleteString(H);
  end;
  if TOcr_OcrEngine.IsLanguageSupported(Lang) then
    Result := TOcr_OcrEngine.TryCreateFromLanguage(Lang);
end;

function RecognizeLines(const Engine: Ocr_IOcrEngine; const Bitmap: Imaging_ISoftwareBitmap;
  out Lines: TArray<string>): Boolean;
var
  Operation: IAsyncOperation_1__Ocr_IOcrResult;
  List: IVectorView_1__Ocr_IOcrLine;
  I: Integer;
begin
  Lines := nil;
  Operation := Engine.RecognizeAsync(Bitmap);
  Result := WaitAsync(Operation, WINDOWS_OCR_TIMEOUT_MS);
  if not Result then
    Exit;
  // Result.Text joins the lines with spaces; keep the line breaks.
  List := Operation.GetResults.Lines;
  SetLength(Lines, List.Size);
  for I := 0 to High(Lines) do
    Lines[I] := TakeHString(List.GetAt(I).Text);
end;

// Two recognizers on the same picture: every line from the one that suits
// its alphabet (the Russian one turns English "up" into "ир", the English
// one turns Russian into Latin garbage).
function MergeLines(const Ru, En: TArray<string>): TArray<string>;
var
  I: Integer;
  RuText, EnText: string;
begin
  if Length(Ru) = Length(En) then
  begin
    SetLength(Result, Length(Ru));
    for I := 0 to High(Ru) do
      if CyrillicShare(Ru[I]) >= 0.5 then
        Result[I] := Ru[I]
      else
        Result[I] := En[I];
    Exit;
  end;
  // The lines do not match: the whole text of one of them.
  RuText := string.Join(' ', Ru);
  EnText := string.Join(' ', En);
  if CyrillicShare(RuText) >= 0.5 then
    Result := Ru
  else
    Result := En;
end;

function RecognizeWindows(const Data: TBytes; const LanguageTag: string;
  out ErrorCode: string): string;
var
  Engine, EnEngine: Ocr_IOcrEngine;
  Pixels: TBytes;
  Width, Height: Cardinal;
  Buffer: IBuffer;
  Access: IBufferByteAccess;
  P: PByte;
  Bitmap: Imaging_ISoftwareBitmap;
  Lines, EnLines: TArray<string>;
begin
  Result := '';
  ErrorCode := '';
  EnEngine := nil;
  if LanguageTag <> '' then
    Engine := CreateOcrEngine(LanguageTag)
  else
  begin
    // Automatic: Russian and English together when both are installed.
    Engine := CreateOcrEngine('ru');
    if Engine <> nil then
    begin
      EnEngine := CreateOcrEngine('en-US');
      if EnEngine = nil then
        EnEngine := CreateOcrEngine('en');
    end;
  end;
  if Engine = nil then
    Engine := TOcr_OcrEngine.TryCreateFromUserProfileLanguages;
  if Engine = nil then
  begin
    ErrorCode := 'windows_no_language';
    Exit;
  end;
  DecodeGray(Data, TOcr_OcrEngine.MaxImageDimension, Pixels, Width, Height);
  Buffer := TBuffer.Create(Length(Pixels));
  OleCheck(Buffer.QueryInterface(IBufferByteAccess, Access));
  OleCheck(Access.Buffer(P));
  Move(Pixels[0], P^, Length(Pixels));
  Buffer.Length := Length(Pixels);
  Bitmap := TImaging_SoftwareBitmap.CreateCopyFromBuffer(Buffer,
    Imaging_BitmapPixelFormat.Gray8, Width, Height);
  if not RecognizeLines(Engine, Bitmap, Lines) then
  begin
    ErrorCode := 'windows_timeout';
    Exit;
  end;
  if (EnEngine <> nil) and RecognizeLines(EnEngine, Bitmap, EnLines) then
    Lines := MergeLines(Lines, EnLines);
  Result := string.Join(sLineBreak, Lines);
end;

{ Tesseract }

function TTesseractStatus.Ready: Boolean;
begin
  Result := (Exe <> '') and (Length(Missing) = 0);
end;

function SplitTesseractLanguages(const Languages: string): TArray<string>;
var
  Part: string;
begin
  Result := nil;
  for Part in Languages.Split(['+', ',', ' ', ';']) do
    if Trim(Part) <> '' then
      Result := Result + [LowerCase(Trim(Part))];
  if Result = nil then
    Result := SplitTesseractLanguages(DEFAULT_TESSERACT_LANGUAGES);
end;

function FindTesseract(const Configured: string): string;
var
  Candidates, Bases: TArray<string>;
  Candidate, Base: string;
  Buffer: array[0..MAX_PATH] of Char;
  FilePart: PChar;
begin
  Result := '';
  if (Configured <> '') and FileExists(Configured) then
    Exit(Configured);
  Candidates := nil;
  Bases := TArray<string>.Create(GetEnvironmentVariable('ProgramW6432'),
    GetEnvironmentVariable('ProgramFiles'), GetEnvironmentVariable('ProgramFiles(x86)'),
    GetEnvironmentVariable('LOCALAPPDATA') + '\Programs', GetEnvironmentVariable('LOCALAPPDATA'));
  for Base in Bases do
    if Base <> '' then
      Candidates := Candidates + [TPath.Combine(Base, 'Tesseract-OCR\tesseract.exe')];
  for Candidate in Candidates do
    if FileExists(Candidate) then
      Exit(Candidate);
  if SearchPath(nil, 'tesseract.exe', nil, Length(Buffer), Buffer, FilePart) > 0 then
    Result := Buffer;
end;

function TesseractDataDir: string;
var
  Base: string;
begin
  Base := GetEnvironmentVariable('LOCALAPPDATA');
  if Base = '' then
    Base := TPath.GetHomePath;
  Result := TPath.Combine(Base, 'LayoutSwitcher\Tesseract\tessdata');
end;

function MissingIn(const Dir: string; const Languages: TArray<string>): TArray<string>;
var
  Lang: string;
begin
  Result := nil;
  for Lang in Languages do
    if (Dir = '') or not FileExists(TPath.Combine(Dir, Lang + '.traineddata')) then
      Result := Result + [Lang];
end;

function TesseractStatus(const Configured, Languages: string): TTesseractStatus;
var
  Wanted, OwnMissing: TArray<string>;
  Bundled: string;
begin
  Result.Exe := FindTesseract(Configured);
  Wanted := SplitTesseractLanguages(Languages);
  // --tessdata-dir replaces the folder of tesseract, so one folder must hold
  // every language: the one of the installation or the downloaded one.
  Bundled := GetEnvironmentVariable('TESSDATA_PREFIX');
  if (Bundled = '') and (Result.Exe <> '') then
    Bundled := TPath.Combine(ExtractFileDir(Result.Exe), 'tessdata');
  Result.DataDir := '';
  Result.Missing := MissingIn(Bundled, Wanted);
  if Length(Result.Missing) = 0 then
    Exit;
  OwnMissing := MissingIn(TesseractDataDir, Wanted);
  Result.DataDir := TesseractDataDir;
  Result.Missing := OwnMissing;
end;

function TesseractDownloadSizeMB(const Languages: TArray<string>): Integer;
var
  Lang: string;
begin
  // tessdata_best: rus and eng are about 15 MB each.
  Result := 0;
  for Lang in Languages do
    Inc(Result, 15);
end;

function QuoteArg(const S: string): string;
begin
  Result := '"' + S + '"';
end;

function RunTesseractProcess(const Status: TTesseractStatus; const Languages: string;
  const ImageFile, OutBase: string; out ErrorText: string): Boolean;
var
  CommandLine, LogFile: string;
  Startup: TStartupInfo;
  Process: TProcessInformation;
  Security: TSecurityAttributes;
  Log: THandle;
  ExitCode: DWORD;
begin
  Result := False;
  ErrorText := '';
  CommandLine := QuoteArg(Status.Exe) + ' ' + QuoteArg(ImageFile) + ' ' + QuoteArg(OutBase) +
    ' -l ' + string.Join('+', SplitTesseractLanguages(Languages)) + ' --psm 3';
  if Status.DataDir <> '' then
    CommandLine := CommandLine + ' --tessdata-dir ' + QuoteArg(ExcludeTrailingPathDelimiter(Status.DataDir));
  LogFile := OutBase + '.log';
  Security := Default(TSecurityAttributes);
  Security.nLength := SizeOf(Security);
  Security.bInheritHandle := True;
  Log := CreateFile(PChar(LogFile), GENERIC_WRITE, FILE_SHARE_READ, @Security,
    CREATE_ALWAYS, FILE_ATTRIBUTE_TEMPORARY, 0);
  try
    Startup := Default(TStartupInfo);
    Startup.cb := SizeOf(Startup);
    Startup.dwFlags := STARTF_USESHOWWINDOW or STARTF_USESTDHANDLES;
    Startup.wShowWindow := SW_HIDE;
    Startup.hStdInput := 0;
    Startup.hStdOutput := Log;
    Startup.hStdError := Log;
    UniqueString(CommandLine);
    if not CreateProcess(nil, PChar(CommandLine), nil, nil, True, CREATE_NO_WINDOW, nil,
      PChar(ExtractFileDir(Status.Exe)), Startup, Process) then
    begin
      ErrorText := SysErrorMessage(GetLastError);
      Exit;
    end;
  finally
    if Log <> INVALID_HANDLE_VALUE then
      CloseHandle(Log);
  end;
  try
    if WaitForSingleObject(Process.hProcess, TESSERACT_TIMEOUT_MS) <> WAIT_OBJECT_0 then
    begin
      TerminateProcess(Process.hProcess, 1);
      ErrorText := T('Tesseract не ответил за минуту.', 'Tesseract did not answer in a minute.');
      Exit;
    end;
    GetExitCodeProcess(Process.hProcess, ExitCode);
    Result := ExitCode = 0;
    if not Result then
    begin
      try
        ErrorText := Trim(TFile.ReadAllText(LogFile, TEncoding.UTF8));
      except
        ErrorText := '';
      end;
      if ErrorText = '' then
        ErrorText := Format('exit code %d', [ExitCode]);
    end;
  finally
    CloseHandle(Process.hThread);
    CloseHandle(Process.hProcess);
    DeleteFile(PChar(LogFile));
  end;
end;

{ TImageOcrThread }

constructor TImageOcrThread.Create(const Request: TImageOcrRequest; const MimeType: string;
  const ImageData: TBytes; ASequence: Cardinal);
begin
  inherited Create(True);
  FreeOnTerminate := False;
  FRequest := Request;
  FMimeType := MimeType;
  FImageData := Copy(ImageData);
  Sequence := ASequence;
end;

procedure TImageOcrThread.RunAi;
var
  SystemPrompt, UserPrompt: string;
begin
  SystemPrompt :=
    'You are an OCR engine. Extract every visible piece of text from the image. ' +
    'Preserve reading order, line breaks and punctuation. Do not describe the ' +
    'image, do not translate, do not add Markdown or comments. Output only the ' +
    'transcribed text. The preferred language is ' + FRequest.PromptLanguage + '.';
  UserPrompt :=
    'Transcribe the image exactly. If a part is unreadable, keep the closest ' +
    'text you can identify and do not invent an explanation.';
  Success := AskAiVision(FRequest.AiConfig, SystemPrompt, UserPrompt, FMimeType, FImageData,
    Text, ErrorCode, ErrorText);
end;

procedure TImageOcrThread.RunWindows;
begin
  if not WindowsOcrSupported then
  begin
    ErrorCode := 'windows_unsupported';
    ErrorText := T('Windows OCR есть только в Windows 10 и 11. Выберите Tesseract в настройках.',
      'Windows OCR needs Windows 10 or 11. Choose Tesseract in the settings.');
    Exit;
  end;
  // WinRT objects of this thread live in the multithreaded apartment.
  CoInitializeEx(nil, COINIT_MULTITHREADED);
  try
    Text := RecognizeWindows(FImageData, FRequest.WindowsLanguage, ErrorCode);
    Success := ErrorCode = '';
    if ErrorCode = 'windows_no_language' then
      ErrorText := T('В Windows нет языка для распознавания текста. Добавьте русский или ' +
        'английский язык в «Параметры → Время и язык → Язык и регион».',
        'Windows has no text recognition language. Add Russian or English in ' +
        '"Settings > Time & language > Language & region".')
    else if ErrorCode = 'windows_timeout' then
      ErrorText := T('Windows OCR не ответил вовремя.', 'Windows OCR did not answer in time.');
  finally
    CoUninitialize;
  end;
end;

procedure TImageOcrThread.RunTesseract;
var
  Status: TTesseractStatus;
  Base, ImageFile, OutBase, Extension: string;
begin
  Status := TesseractStatus(FRequest.TesseractExe, FRequest.TesseractLanguages);
  if not Status.Ready then
  begin
    ErrorCode := 'tesseract_missing';
    if Status.Exe = '' then
      ErrorText := T('Tesseract не установлен. Установите его на вкладке «Распознавание текста».',
        'Tesseract is not installed. Install it on the "Text recognition" tab.')
    else
      ErrorText := Format(T('Для Tesseract не скачаны языки: %s. Скачайте их на вкладке ' +
        '«Распознавание текста».', 'Tesseract languages are not downloaded: %s. Download ' +
        'them on the "Text recognition" tab.'), [string.Join(', ', Status.Missing)]);
    Exit;
  end;
  if FMimeType = 'image/png' then
    Extension := '.png'
  else
    Extension := '.jpg';
  Base := TPath.Combine(TPath.GetTempPath, 'LayoutSwitcher-ocr-' + IntToStr(GetCurrentThreadId));
  ImageFile := Base + Extension;
  OutBase := Base + '-out';
  try
    TFile.WriteAllBytes(ImageFile, FImageData);
    Success := RunTesseractProcess(Status, FRequest.TesseractLanguages, ImageFile, OutBase,
      ErrorText);
    if Success then
      Text := TFile.ReadAllText(OutBase + '.txt', TEncoding.UTF8)
    else
      ErrorCode := 'tesseract_failed';
  finally
    DeleteFile(PChar(ImageFile));
    DeleteFile(PChar(OutBase + '.txt'));
  end;
end;

procedure TImageOcrThread.Execute;
var
  Started: Cardinal;
begin
  Started := GetTickCount;
  try
    case FRequest.Engine of
      OCR_ENGINE_TESSERACT: RunTesseract;
      OCR_ENGINE_AI: RunAi;
    else
      RunWindows;
    end;
  except
    on E: Exception do
    begin
      Success := False;
      ErrorCode := 'exception_' + E.ClassName;
      ErrorText := E.Message;
    end;
  end;
  // Tesseract ends the page with a form feed.
  Text := Trim(StringReplace(Text, #12, '', [rfReplaceAll]));
  ElapsedMS := GetTickCount - Started;
  if Success and (Text = '') then
  begin
    Success := False;
    ErrorCode := 'empty';
    ErrorText := T('Текст на изображении не найден.', 'No text was found in the image.');
  end;
  if Success then
    ErrorText := ''
  else if ErrorText = '' then
    ErrorText := T('Не удалось распознать текст.', 'Text recognition failed.');
end;

{ TTesseractSetupThread }

constructor TTesseractSetupThread.Create(Kind: TTesseractSetupKind;
  const Languages: TArray<string>; NotifyWnd: HWND; ProgressMsg, DoneMsg: UINT);
begin
  inherited Create(True);
  FreeOnTerminate := False;
  FKind := Kind;
  FLanguages := Languages;
  FNotifyWnd := NotifyWnd;
  FProgressMsg := ProgressMsg;
  FDoneMsg := DoneMsg;
end;

procedure TTesseractSetupThread.ReceiveData(const Sender: TObject;
  ContentLength, ReadCount: Int64; var Abort: Boolean);
begin
  Abort := Terminated;
  if Abort or (GetTickCount - FLastReport < 150) then
    Exit;
  FLastReport := GetTickCount;
  if ContentLength > 0 then
    PostMessage(FNotifyWnd, FProgressMsg, 0, LPARAM(ReadCount * 100 div ContentLength))
  else
    PostMessage(FNotifyWnd, FProgressMsg, 0, LPARAM(-1));
end;

procedure TTesseractSetupThread.Download(const Url, FileName: string);
var
  Client: THTTPClient;
  Response: IHTTPResponse;
  Stream: TFileStream;
  Temp: string;
begin
  Temp := FileName + '.part';
  Client := THTTPClient.Create;
  try
    Client.UserAgent := 'LayoutSwitcher';
    Client.HandleRedirects := True;
    Client.OnReceiveData := ReceiveData;
    Stream := TFileStream.Create(Temp, fmCreate);
    try
      Response := Client.Get(Url, Stream);
    finally
      Stream.Free;
    end;
    if Terminated then
      Abort;
    if Response.StatusCode <> 200 then
      raise Exception.CreateFmt('HTTP %d: %s', [Response.StatusCode, Url]);
  finally
    Client.Free;
  end;
  if FileExists(FileName) then
    DeleteFile(PChar(FileName));
  if not RenameFile(Temp, FileName) then
    RaiseLastOSError;
end;

procedure TTesseractSetupThread.DownloadLanguages;
var
  Lang: string;
begin
  ForceDirectories(TesseractDataDir);
  for Lang in FLanguages do
  begin
    if Terminated then
      Exit;
    DiagnosticsLogFmt('ocr.tesseract_download lang=%s', [Lang]);
    Download(Format(TESSDATA_URL, [Lang]),
      TPath.Combine(TesseractDataDir, Lang + '.traineddata'));
  end;
end;

procedure TTesseractSetupThread.DownloadAndRunInstaller;
var
  Client: THTTPClient;
  Response: IHTTPResponse;
  Json: TJSONValue;
  Assets: TJSONArray;
  Asset: TJSONValue;
  Name, Url, FileName: string;
  Info: TShellExecuteInfo;
begin
  Url := '';
  Client := THTTPClient.Create;
  try
    Client.UserAgent := 'LayoutSwitcher';
    Client.Accept := 'application/vnd.github+json';
    Response := Client.Get(TESSERACT_RELEASES_API);
    if Response.StatusCode <> 200 then
      raise Exception.CreateFmt('HTTP %d: %s', [Response.StatusCode, TESSERACT_RELEASES_API]);
    Json := TJSONObject.ParseJSONValue(Response.ContentAsString(TEncoding.UTF8));
    try
      if (Json <> nil) and Json.TryGetValue<TJSONArray>('assets', Assets) then
        for Asset in Assets do
        begin
          Name := Asset.GetValue<string>('name', '');
          if Name.ToLower.Contains('w64-setup') and Name.ToLower.EndsWith('.exe') then
          begin
            Url := Asset.GetValue<string>('browser_download_url', '');
            Break;
          end;
        end;
    finally
      Json.Free;
    end;
  finally
    Client.Free;
  end;
  if Url = '' then
    raise Exception.Create(T('Не найден установщик Tesseract для Windows.',
      'The Tesseract installer for Windows was not found.'));
  FileName := TPath.Combine(TPath.GetTempPath, Name);
  DiagnosticsLogFmt('ocr.tesseract_installer name=%s', [Name]);
  Download(Url, FileName);
  if Terminated then
    Exit;
  // The installer asks for administrator rights and the components itself.
  PostMessage(FNotifyWnd, FProgressMsg, 1, LPARAM(-1));
  Info := Default(TShellExecuteInfo);
  Info.cbSize := SizeOf(Info);
  Info.fMask := SEE_MASK_NOCLOSEPROCESS;
  Info.lpVerb := 'open';
  Info.lpFile := PChar(FileName);
  Info.nShow := SW_SHOWNORMAL;
  if not ShellExecuteEx(@Info) then
    RaiseLastOSError;
  try
    while WaitForSingleObject(Info.hProcess, 250) = WAIT_TIMEOUT do
      if Terminated then
        Exit;
  finally
    CloseHandle(Info.hProcess);
    DeleteFile(PChar(FileName));
  end;
end;

procedure TTesseractSetupThread.Execute;
var
  Error: PChar;
begin
  CoInitializeEx(nil, COINIT_APARTMENTTHREADED);
  try
    try
      if FKind = tskInstaller then
        DownloadAndRunInstaller
      else
        DownloadLanguages;
    except
      on E: EAbort do
        FError := '';
      on E: Exception do
        FError := E.Message;
    end;
  finally
    CoUninitialize;
  end;
  if FError <> '' then
  begin
    DiagnosticsLogFmt('ocr.tesseract_setup error="%s"', [FError]);
    Error := StrNew(PChar(FError));
    if not PostMessage(FNotifyWnd, FDoneMsg, 0, LPARAM(Error)) then
      StrDispose(Error);
  end
  else
    PostMessage(FNotifyWnd, FDoneMsg, WPARAM(not Terminated), 0);
end;

end.
