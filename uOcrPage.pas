unit uOcrPage;

// The "Text recognition" page of the settings window: the engine for
// "Recognize text in image" (Windows OCR by default, Tesseract, the AI
// service) and its options.  Tesseract files are offered for download only
// after the user chose Tesseract.  Built in code on a page of the settings
// window.

interface

uses
  Winapi.Windows, Winapi.Messages,
  System.SysUtils, System.Classes, System.Math,
  Vcl.Controls, Vcl.Forms, Vcl.StdCtrls, Vcl.ComCtrls, Vcl.Dialogs,
  uSettings, uImageOcr;

type
  TOcrPage = class(TComponent)
  private
    FPage: TTabSheet;
    FWnd: HWND;
    FLoading: Boolean;
    FWindowsLanguages: TArray<TOcrLanguage>;
    FWindowsLanguage: string;
    FSetup: TTesseractSetupThread;
    FSetupKind: TTesseractSetupKind;
    FSetupStage: Integer;
    FPercent: Integer;
    FLastError: string;
    FOnChange: TNotifyEvent;
    lblIntro: TLabel;
    lblEngine: TLabel;
    cbEngine: TComboBox;
    lblWinLanguage: TLabel;
    cbWinLanguage: TComboBox;
    lblWinHint: TLabel;
    lblTessPath: TLabel;
    edTessPath: TEdit;
    btnBrowse: TButton;
    lblTessLanguages: TLabel;
    cbTessLanguages: TComboBox;
    lblTessStatus: TLabel;
    btnTessSetup: TButton;
    pbTess: TProgressBar;
    lblAiHint: TLabel;
    function S(Value: Integer): Integer;
    function MakeLabel(X, Y, W, H: Integer; WordWrap: Boolean): TLabel;
    function MakeCombo(X, Y, W: Integer): TComboBox;
    function TessLanguages: string;
    function CurrentStatus: TTesseractStatus;
    procedure FillWindowsLanguages;
    procedure UpdateView;
    procedure UpdateTesseractStatus;
    procedure EngineChange(Sender: TObject);
    procedure ValueChange(Sender: TObject);
    procedure BrowseClick(Sender: TObject);
    procedure SetupClick(Sender: TObject);
    procedure OfferTesseractSetup;
    procedure StartSetup(Kind: TTesseractSetupKind);
    procedure WndMethod(var Message: TMessage);
    procedure Changed;
  public
    constructor CreatePage(AOwner: TComponent; Page: TTabSheet);
    destructor Destroy; override;
    procedure Load(const Settings: TLSSettings);
    procedure Save(var Settings: TLSSettings);
    procedure ApplyLanguage;
    function Busy: Boolean;
    // Raised when the user changed a value: Save and apply the settings.
    property OnChange: TNotifyEvent read FOnChange write FOnChange;
  end;

implementation

uses
  uLocale;

const
  WM_OCR_SETUP_PROGRESS = WM_APP + 44;
  WM_OCR_SETUP_DONE = WM_APP + 45;
  TESS_LANGUAGE_VALUES: array[0..2] of string = ('rus+eng', 'rus', 'eng');

{ TOcrPage }

constructor TOcrPage.CreatePage(AOwner: TComponent; Page: TTabSheet);
begin
  inherited Create(AOwner);
  FPage := Page;
  FWnd := AllocateHWnd(WndMethod);
  lblIntro := MakeLabel(12, 8, 480, 46, True);
  lblEngine := MakeLabel(12, 65, 220, 17, False);
  cbEngine := MakeCombo(240, 62, 252);
  cbEngine.OnChange := EngineChange;

  // Windows OCR
  lblWinLanguage := MakeLabel(12, 101, 220, 17, False);
  cbWinLanguage := MakeCombo(240, 98, 252);
  cbWinLanguage.OnChange := ValueChange;
  lblWinHint := MakeLabel(12, 130, 480, 64, True);

  // Tesseract
  lblTessPath := MakeLabel(12, 101, 480, 17, False);
  edTessPath := TEdit.Create(Owner);
  edTessPath.Parent := FPage;
  edTessPath.SetBounds(S(12), S(121), S(390), S(23));
  edTessPath.OnExit := ValueChange;
  btnBrowse := TButton.Create(Owner);
  btnBrowse.Parent := FPage;
  btnBrowse.SetBounds(S(408), S(120), S(84), S(25));
  btnBrowse.OnClick := BrowseClick;
  lblTessLanguages := MakeLabel(12, 157, 220, 17, False);
  cbTessLanguages := MakeCombo(240, 154, 252);
  cbTessLanguages.OnChange := ValueChange;
  lblTessStatus := MakeLabel(12, 188, 480, 48, True);
  pbTess := TProgressBar.Create(Owner);
  pbTess.Parent := FPage;
  pbTess.SetBounds(S(12), S(246), S(300), S(10));
  pbTess.Visible := False;
  btnTessSetup := TButton.Create(Owner);
  btnTessSetup.Parent := FPage;
  btnTessSetup.SetBounds(S(322), S(240), S(170), S(25));
  btnTessSetup.OnClick := SetupClick;

  // AI service
  lblAiHint := MakeLabel(12, 101, 480, 64, True);

  ApplyLanguage;
end;

destructor TOcrPage.Destroy;
begin
  if FSetup <> nil then
  begin
    FSetup.Terminate;
    FSetup.WaitFor;
    FreeAndNil(FSetup);
  end;
  DeallocateHWnd(FWnd);
  inherited;
end;

function TOcrPage.S(Value: Integer): Integer;
begin
  Result := MulDiv(Value, Screen.PixelsPerInch, 96);
end;

function TOcrPage.MakeLabel(X, Y, W, H: Integer; WordWrap: Boolean): TLabel;
begin
  // Owned by the form: the theme of the settings window colors them.
  Result := TLabel.Create(Owner);
  Result.Parent := FPage;
  Result.AutoSize := False;
  Result.WordWrap := WordWrap;
  Result.ShowAccelChar := False;
  Result.SetBounds(S(X), S(Y), S(W), S(H));
end;

function TOcrPage.MakeCombo(X, Y, W: Integer): TComboBox;
begin
  Result := TComboBox.Create(Owner);
  Result.Parent := FPage;
  Result.Style := csDropDownList;
  Result.SetBounds(S(X), S(Y), S(W), S(21));
end;

function TOcrPage.Busy: Boolean;
begin
  Result := FSetup <> nil;
end;

function TOcrPage.TessLanguages: string;
begin
  if (cbTessLanguages.ItemIndex >= 0) and (cbTessLanguages.ItemIndex <= High(TESS_LANGUAGE_VALUES)) then
    Result := TESS_LANGUAGE_VALUES[cbTessLanguages.ItemIndex]
  else
    Result := DEFAULT_TESSERACT_LANGUAGES;
end;

function TOcrPage.CurrentStatus: TTesseractStatus;
begin
  Result := TesseractStatus(Trim(edTessPath.Text), TessLanguages);
end;

procedure TOcrPage.FillWindowsLanguages;
var
  Lang: TOcrLanguage;
begin
  if FWindowsLanguages = nil then
    FWindowsLanguages := WindowsOcrLanguages;
  cbWinLanguage.Items.BeginUpdate;
  try
    cbWinLanguage.Items.Clear;
    cbWinLanguage.Items.Add(T('Автоматически (русский, если установлен)',
      'Automatic (Russian when installed)'));
    for Lang in FWindowsLanguages do
      cbWinLanguage.Items.Add(Lang.Name);
  finally
    cbWinLanguage.Items.EndUpdate;
  end;
  cbWinLanguage.ItemIndex := 0;
  for var I := 0 to High(FWindowsLanguages) do
    if SameText(FWindowsLanguages[I].Tag, FWindowsLanguage) then
      cbWinLanguage.ItemIndex := I + 1;
end;

procedure TOcrPage.ApplyLanguage;
var
  I: Integer;
begin
  lblIntro.Caption := T(
    'Радиальное меню → «С экрана»: экраны замирают, выделите область с текстом. ' +
    'Или скопируйте изображение и выберите в меню значка в трее «Текст в буфере ' +
    'обмена → Распознать текст на изображении».',
    'Radial menu > "On screen": the screens freeze, select the area with text. Or ' +
    'copy an image and choose "Text in clipboard > Recognize text in image" in the ' +
    'tray icon menu.');
  lblEngine.Caption := T('Распознавать с помощью:', 'Recognize with:');
  I := cbEngine.ItemIndex;
  cbEngine.Items.Clear;
  cbEngine.Items.Add(T('Windows OCR — встроено, без интернета', 'Windows OCR - built in, offline'));
  cbEngine.Items.Add(T('Tesseract — русский и английский, без интернета',
    'Tesseract - Russian and English, offline'));
  cbEngine.Items.Add(T('Сервис ИИ со вкладки «Сервисы»', 'AI service of the Services tab'));
  cbEngine.ItemIndex := Max(I, 0);
  lblWinLanguage.Caption := T('Язык текста:', 'Text language:');
  lblTessPath.Caption := T('Программа tesseract.exe (пусто — найти автоматически):',
    'tesseract.exe (empty = find automatically):');
  edTessPath.TextHint := T('C:\Program Files\Tesseract-OCR\tesseract.exe',
    'C:\Program Files\Tesseract-OCR\tesseract.exe');
  btnBrowse.Caption := T('Обзор...', 'Browse...');
  lblTessLanguages.Caption := T('Языки:', 'Languages:');
  I := cbTessLanguages.ItemIndex;
  cbTessLanguages.Items.Clear;
  cbTessLanguages.Items.Add(T('Русский + английский (rus+eng)', 'Russian + English (rus+eng)'));
  cbTessLanguages.Items.Add(T('Русский (rus)', 'Russian (rus)'));
  cbTessLanguages.Items.Add(T('Английский (eng)', 'English (eng)'));
  cbTessLanguages.ItemIndex := Max(I, 0);
  lblAiHint.Caption := T(
    'Изображение отправляется в сервис ИИ, выбранный на вкладке «Сервисы». Нужен ' +
    'Claude или OpenAI-совместимый сервис с моделью, понимающей изображения; ' +
    'бесплатный Pollinations.ai изображения не принимает.',
    'The image is sent to the AI service chosen on the Services tab. It needs Claude ' +
    'or an OpenAI-compatible service with a vision model; the free Pollinations.ai ' +
    'does not accept images.');
  if not FLoading then
    FillWindowsLanguages;
  UpdateView;
end;

procedure TOcrPage.Load(const Settings: TLSSettings);
var
  I: Integer;
begin
  FLoading := True;
  try
    cbEngine.ItemIndex := EnsureRange(Settings.OcrEngine, 0, cbEngine.Items.Count - 1);
    FWindowsLanguage := Settings.OcrWindowsLanguage;
    FillWindowsLanguages;
    edTessPath.Text := Settings.TesseractPath;
    cbTessLanguages.ItemIndex := 0;
    for I := 0 to High(TESS_LANGUAGE_VALUES) do
      if SameText(TESS_LANGUAGE_VALUES[I], Settings.TesseractLanguages) then
        cbTessLanguages.ItemIndex := I;
  finally
    FLoading := False;
  end;
  UpdateView;
end;

procedure TOcrPage.Save(var Settings: TLSSettings);
begin
  Settings.OcrEngine := Max(cbEngine.ItemIndex, 0);
  if cbWinLanguage.ItemIndex > 0 then
    FWindowsLanguage := FWindowsLanguages[cbWinLanguage.ItemIndex - 1].Tag
  else
    FWindowsLanguage := '';
  Settings.OcrWindowsLanguage := FWindowsLanguage;
  Settings.TesseractPath := Trim(edTessPath.Text);
  Settings.TesseractLanguages := TessLanguages;
end;

procedure TOcrPage.UpdateView;
var
  Engine: Integer;
  HasRussian: Boolean;
  Lang: TOcrLanguage;
begin
  Engine := cbEngine.ItemIndex;
  lblWinLanguage.Visible := Engine = OCR_ENGINE_WINDOWS;
  cbWinLanguage.Visible := Engine = OCR_ENGINE_WINDOWS;
  lblWinHint.Visible := Engine = OCR_ENGINE_WINDOWS;
  lblTessPath.Visible := Engine = OCR_ENGINE_TESSERACT;
  edTessPath.Visible := Engine = OCR_ENGINE_TESSERACT;
  btnBrowse.Visible := Engine = OCR_ENGINE_TESSERACT;
  lblTessLanguages.Visible := Engine = OCR_ENGINE_TESSERACT;
  cbTessLanguages.Visible := Engine = OCR_ENGINE_TESSERACT;
  lblTessStatus.Visible := Engine = OCR_ENGINE_TESSERACT;
  btnTessSetup.Visible := Engine = OCR_ENGINE_TESSERACT;
  pbTess.Visible := (Engine = OCR_ENGINE_TESSERACT) and (FSetup <> nil);
  lblAiHint.Visible := Engine = OCR_ENGINE_AI;
  if Engine = OCR_ENGINE_WINDOWS then
  begin
    HasRussian := False;
    for Lang in FWindowsLanguages do
      if Lang.Tag.ToLower.StartsWith('ru') then
        HasRussian := True;
    if not WindowsOcrSupported then
      lblWinHint.Caption := T('Windows OCR есть только в Windows 10 и 11.',
        'Windows OCR needs Windows 10 or 11.')
    else if FWindowsLanguages = nil then
      lblWinHint.Caption := T('В Windows не установлен ни один язык распознавания текста. ' +
        'Добавьте язык в «Параметры → Время и язык → Язык и регион».',
        'Windows has no text recognition language. Add one in "Settings > Time & ' +
        'language > Language & region".')
    else if not HasRussian then
      lblWinHint.Caption := T('Русского языка распознавания в Windows нет: добавьте ' +
        'русский язык в «Параметры → Время и язык → Язык и регион» или выберите Tesseract.',
        'Windows has no Russian recognizer: add Russian in "Settings > Time & language > ' +
        'Language & region" or choose Tesseract.')
    else
      lblWinHint.Caption := T('Windows OCR распознаёт один язык за раз; русский ' +
        'распознаватель читает и латиницу.', 'Windows OCR reads one language at a time; ' +
        'the Russian recognizer also reads Latin letters.');
  end
  else if Engine = OCR_ENGINE_TESSERACT then
    UpdateTesseractStatus;
end;

procedure TOcrPage.UpdateTesseractStatus;
var
  Status: TTesseractStatus;
begin
  if FSetup <> nil then
  begin
    if FSetupKind = tskLanguages then
      lblTessStatus.Caption := T('Скачиваются языки', 'Downloading languages')
    else if FSetupStage = 1 then
      lblTessStatus.Caption := T('Идёт установка Tesseract — завершите её в окне установщика.',
        'Installing Tesseract - finish it in the installer window.')
    else
      lblTessStatus.Caption := T('Скачивается установщик Tesseract', 'Downloading the Tesseract installer');
    if FPercent >= 0 then
      lblTessStatus.Caption := lblTessStatus.Caption + Format('... %d%%', [FPercent])
    else if FSetupStage = 0 then
      lblTessStatus.Caption := lblTessStatus.Caption + '...';
    btnTessSetup.Caption := T('Отмена', 'Cancel');
    btnTessSetup.Visible := FSetupStage = 0;
    Exit;
  end;
  Status := CurrentStatus;
  if Status.Exe = '' then
  begin
    lblTessStatus.Caption := T('Tesseract не найден на компьютере.', 'Tesseract is not found.');
    btnTessSetup.Caption := T('Скачать и установить...', 'Download and install...');
    btnTessSetup.Visible := True;
  end
  else if Length(Status.Missing) > 0 then
  begin
    lblTessStatus.Caption := Format(T('Найден: %s'#13#10'Нет языков: %s.',
      'Found: %s'#13#10'Missing languages: %s.'), [Status.Exe, string.Join(', ', Status.Missing)]);
    btnTessSetup.Caption := Format(T('Скачать языки (%d МБ)', 'Download languages (%d MB)'),
      [TesseractDownloadSizeMB(Status.Missing)]);
    btnTessSetup.Visible := True;
  end
  else
  begin
    lblTessStatus.Caption := Format(T('Готово: %s', 'Ready: %s'), [Status.Exe]);
    btnTessSetup.Visible := False;
  end;
  if FLastError <> '' then
    lblTessStatus.Caption := lblTessStatus.Caption + #13#10 + T('Ошибка: ', 'Error: ') + FLastError;
end;

procedure TOcrPage.Changed;
begin
  if not FLoading and Assigned(FOnChange) then
    FOnChange(Self);
end;

procedure TOcrPage.EngineChange(Sender: TObject);
begin
  if FLoading then
    Exit;
  FLastError := '';
  UpdateView;
  Changed;
  // Only now, when Tesseract is chosen, its files are offered.
  if cbEngine.ItemIndex = OCR_ENGINE_TESSERACT then
    OfferTesseractSetup;
end;

procedure TOcrPage.ValueChange(Sender: TObject);
begin
  if FLoading then
    Exit;
  UpdateView;
  Changed;
end;

procedure TOcrPage.BrowseClick(Sender: TObject);
var
  Dialog: TOpenDialog;
begin
  Dialog := TOpenDialog.Create(nil);
  try
    Dialog.Filter := 'tesseract.exe|tesseract.exe|*.exe|*.exe';
    Dialog.Options := Dialog.Options + [ofFileMustExist];
    if edTessPath.Text <> '' then
      Dialog.InitialDir := ExtractFileDir(edTessPath.Text);
    if Dialog.Execute then
    begin
      edTessPath.Text := Dialog.FileName;
      ValueChange(Sender);
    end;
  finally
    Dialog.Free;
  end;
end;

procedure TOcrPage.OfferTesseractSetup;
var
  Status: TTesseractStatus;
  Question: string;
begin
  if FSetup <> nil then
    Exit;
  Status := CurrentStatus;
  if Status.Ready then
    Exit;
  if Status.Exe = '' then
    Question := T('Tesseract не установлен. Скачать установщик Tesseract для Windows ' +
      '(около 50 МБ, сборка UB Mannheim с GitHub) и запустить его?'#13#10#13#10 +
      'В установщике отметьте русский язык (Additional language data → Russian) — ' +
      'или LayoutSwitcher скачает его позже.',
      'Tesseract is not installed. Download the Tesseract installer for Windows (about ' +
      '50 MB, UB Mannheim build from GitHub) and run it?'#13#10#13#10'In the installer, ' +
      'check Russian (Additional language data > Russian) - or LayoutSwitcher downloads ' +
      'it later.')
  else
    Question := Format(T('Для Tesseract нет языков: %s. Скачать их (%d МБ, tessdata_best с ' +
      'GitHub)?', 'Tesseract has no languages: %s. Download them (%d MB, tessdata_best from ' +
      'GitHub)?'), [string.Join(', ', Status.Missing), TesseractDownloadSizeMB(Status.Missing)]);
  if MessageBox(GetParentForm(FPage).Handle, PChar(Question), 'LayoutSwitcher',
    MB_YESNO or MB_ICONQUESTION) <> IDYES then
    Exit;
  if Status.Exe = '' then
    StartSetup(tskInstaller)
  else
    StartSetup(tskLanguages);
end;

procedure TOcrPage.SetupClick(Sender: TObject);
begin
  if FSetup <> nil then
  begin
    FSetup.Terminate;
    Exit;
  end;
  FLastError := '';
  OfferTesseractSetup;
end;

procedure TOcrPage.StartSetup(Kind: TTesseractSetupKind);
var
  Status: TTesseractStatus;
begin
  Status := CurrentStatus;
  FSetupKind := Kind;
  FSetupStage := 0;
  FPercent := -1;
  FLastError := '';
  if Kind = tskLanguages then
    FSetup := TTesseractSetupThread.Create(Kind, Status.Missing, FWnd,
      WM_OCR_SETUP_PROGRESS, WM_OCR_SETUP_DONE)
  else
    FSetup := TTesseractSetupThread.Create(Kind, nil, FWnd,
      WM_OCR_SETUP_PROGRESS, WM_OCR_SETUP_DONE);
  pbTess.Style := pbstMarquee;
  FSetup.Start;
  UpdateView;
end;

procedure TOcrPage.WndMethod(var Message: TMessage);
var
  ErrorText: PChar;
  Status: TTesseractStatus;
begin
  case Message.Msg of
    WM_OCR_SETUP_PROGRESS:
      begin
        FSetupStage := Integer(Message.WParam);
        FPercent := Integer(Message.LParam);
        if FPercent < 0 then
          pbTess.Style := pbstMarquee
        else
        begin
          pbTess.Style := pbstNormal;
          pbTess.Position := FPercent;
        end;
        UpdateView;
      end;
    WM_OCR_SETUP_DONE:
      begin
        if FSetup <> nil then
        begin
          FSetup.WaitFor;
          FreeAndNil(FSetup);
        end;
        ErrorText := PChar(Message.LParam);
        if ErrorText <> nil then
        begin
          FLastError := ErrorText;
          StrDispose(ErrorText);
        end;
        UpdateView;
        // After the installer: the languages it did not install.
        Status := CurrentStatus;
        if (Message.WParam = 1) and (cbEngine.ItemIndex = OCR_ENGINE_TESSERACT) and
           (Status.Exe <> '') and not Status.Ready then
          OfferTesseractSetup;
      end;
  else
    Message.Result := DefWindowProc(FWnd, Message.Msg, Message.WParam, Message.LParam);
  end;
end;

end.
