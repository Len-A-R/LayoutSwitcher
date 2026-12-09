unit uExplainWindow;

// The window with the AI explanation of the selected text, in the style of
// Windows 11: light or dark like the system, the title bar in the colour of
// the content, rounded corners, the selected text as a quote card with the
// accent colour, the answer rendered from Markdown (headings, lists, bold,
// code), an animated accent line while waiting, flat buttons.  Esc closes.

interface

uses
  Winapi.Windows, Winapi.Messages,
  System.SysUtils, System.Classes, System.Types, System.UITypes,
  Vcl.Controls, Vcl.Forms, Vcl.StdCtrls, Vcl.ExtCtrls, Vcl.Graphics, Vcl.ComCtrls,
  uModernUI;

type
  TExplainTextEvent = procedure(Sender: TObject; const Text: string) of object;

  TExplainWindow = class(TForm)
  private
    FTheme: TUiTheme;
    FFontName: string;
    FHeader: TPanel;
    FHint: TLabel;
    FQuote: TPanel;
    FQuoteBar: TPanel;
    FQuoteText: TLabel;
    // "Text in image": the picture instead of the quote card.
    FPreviewCard: TPanel;
    FPreview: TImage;
    FImageMode: Boolean;
    FImageWidth, FImageHeight: Integer;
    FLoading: TPaintBox;
    FLoadingTimer: TTimer;
    FLoadingPos: Integer;
    FBody: TPanel;
    FAnswer: TRichEdit;
    FFooter: TPanel;
    FStatus: TLabel;
    FCopy: TFlatButton;
    FRead: TFlatButton;
    FTranslate: TFlatButton;
    FClose: TFlatButton;
    FCopyTimer: TTimer;
    FPlainAnswer: string;
    FOnRead: TExplainTextEvent;
    FOnTranslate: TExplainTextEvent;
    procedure CopyClick(Sender: TObject);
    procedure ReadClick(Sender: TObject);
    procedure TranslateClick(Sender: TObject);
    procedure CloseClick(Sender: TObject);
    procedure CopyTimerTick(Sender: TObject);
    procedure LoadingTick(Sender: TObject);
    procedure LoadingPaint(Sender: TObject);
    procedure FormKeyDown(Sender: TObject; var Key: Word; Shift: TShiftState);
    procedure FormResize(Sender: TObject);
    procedure AnswerHideCaret(Sender: TObject);
    procedure AnswerMouseUp(Sender: TObject; Button: TMouseButton; Shift: TShiftState;
      X, Y: Integer);
    procedure AnswerKeyUp(Sender: TObject; var Key: Word; Shift: TShiftState);
    function S(Value: Integer): Integer;
    procedure ApplyTheme;
    procedure ApplyWindowFrame;
    procedure LayoutQuote;
    procedure LayoutPreview;
    procedure PlaceNearCursor;
    procedure PlaceForImage(const Area: TRect);
    procedure SetLoading(Value: Boolean);
    procedure RenderAnswer(const Markdown: string);
    procedure RenderPlain(const Text: string; Color: TColor; Italic: Boolean);
    procedure SetParagraphSpacing;
  protected
    procedure CreateWnd; override;
  public
    constructor Create(AOwner: TComponent); override;
    // Shows the window for a new question; Service names the AI service.
    procedure StartQuestion(const Text, Service: string);
    // Shows the window for a picture being recognized; Engine names the OCR.
    // Area: where the picture was selected on the screen (empty: the picture
    // came from the clipboard) - the window opens next to it, on its monitor.
    procedure StartImage(Image: TBitmap; const Engine: string; const Area: TRect);
    procedure ShowAnswer(const Answer: string; ElapsedMS: Cardinal);
    procedure ShowError(const Text: string);
    // The answer without Markdown ('' while waiting or after an error).
    property PlainAnswer: string read FPlainAnswer;
    property OnRead: TExplainTextEvent read FOnRead write FOnRead;
    property OnTranslate: TExplainTextEvent read FOnTranslate write FOnTranslate;
  end;

implementation

uses
  Winapi.DwmApi, Winapi.RichEdit, Winapi.UxTheme, System.Win.Registry, System.Math, System.StrUtils,
  Vcl.Clipbrd, uLocale;


{ TExplainWindow }

function TExplainWindow.S(Value: Integer): Integer;
begin
  Result := MulDiv(Value, Screen.PixelsPerInch, 96);
end;

constructor TExplainWindow.Create(AOwner: TComponent);

  function NewPanel(AParent: TWinControl; AAlign: TAlign): TPanel;
  begin
    Result := TPanel.Create(Self);
    Result.Parent := AParent;
    Result.Align := AAlign;
    Result.BevelOuter := bvNone;
    Result.ParentBackground := False;
    Result.ShowCaption := False;
  end;

begin
  inherited CreateNew(AOwner);
  BorderStyle := bsSizeable;
  BorderIcons := [biSystemMenu];
  FormStyle := fsStayOnTop;
  Position := poDesigned;
  KeyPreview := True;
  OnKeyDown := FormKeyDown;
  OnResize := FormResize;
  // Windows 11 text font when present.
  if Screen.Fonts.IndexOf('Segoe UI Variable Text') >= 0 then
    FFontName := 'Segoe UI Variable Text'
  else
    FFontName := 'Segoe UI';
  Font.Name := FFontName;
  Font.Size := 9;
  ClientWidth := S(520);
  ClientHeight := S(380);
  Constraints.MinWidth := S(340);
  Constraints.MinHeight := S(240);

  FFooter := NewPanel(Self, alBottom);
  FFooter.Height := S(56);
  FFooter.Padding.SetBounds(S(16), S(12), S(16), S(12));

  // alRight: the larger Left is further right.
  FClose := TFlatButton.Create(Self);
  FClose.Parent := FFooter;
  FClose.Left := 2000;
  FClose.Align := alRight;
  FClose.Width := S(104);
  FClose.Primary := True;
  FClose.OnClick := CloseClick;

  FCopy := TFlatButton.Create(Self);
  FCopy.Parent := FFooter;
  FCopy.Left := 1000;
  FCopy.Align := alRight;
  FCopy.Width := S(124);
  FCopy.AlignWithMargins := True;
  FCopy.Margins.SetBounds(0, 0, S(8), 0);
  FCopy.OnClick := CopyClick;

  FTranslate := TFlatButton.Create(Self);
  FTranslate.Parent := FFooter;
  FTranslate.Left := 900;
  FTranslate.Align := alRight;
  FTranslate.Width := S(104);
  FTranslate.AlignWithMargins := True;
  FTranslate.Margins.SetBounds(0, 0, S(8), 0);
  FTranslate.Caption := T('Перевести', 'Translate');
  FTranslate.OnClick := TranslateClick;

  FRead := TFlatButton.Create(Self);
  FRead.Parent := FFooter;
  FRead.Left := 800;
  FRead.Align := alRight;
  FRead.Width := S(104);
  FRead.AlignWithMargins := True;
  FRead.Margins.SetBounds(0, 0, S(8), 0);
  FRead.Caption := T('Прочитать', 'Read aloud');
  FRead.OnClick := ReadClick;

  FStatus := TLabel.Create(Self);
  FStatus.Parent := FFooter;
  FStatus.Align := alClient;
  FStatus.Layout := tlCenter;
  FStatus.EllipsisPosition := epEndEllipsis;
  FStatus.Font.Size := 8;
  FStatus.ShowAccelChar := False;

  // alTop: the smaller Top is higher.
  FHeader := NewPanel(Self, alTop);
  FHeader.Top := 0;
  FHeader.Padding.SetBounds(S(20), S(14), S(20), S(6));

  FHint := TLabel.Create(Self);
  FHint.Parent := FHeader;
  FHint.Top := 0;
  FHint.Align := alTop;
  FHint.Font.Size := 8;
  FHint.ShowAccelChar := False;

  FQuote := NewPanel(FHeader, alTop);
  FQuote.Top := 1000;
  FQuote.AlignWithMargins := True;
  FQuote.Margins.SetBounds(0, S(6), 0, 0);

  FQuoteBar := NewPanel(FQuote, alLeft);
  FQuoteBar.Width := S(3);

  FQuoteText := TLabel.Create(Self);
  FQuoteText.Parent := FQuote;
  FQuoteText.Align := alClient;
  FQuoteText.AlignWithMargins := True;
  FQuoteText.Margins.SetBounds(S(12), S(8), S(12), S(8));
  FQuoteText.WordWrap := True;
  FQuoteText.ShowAccelChar := False;
  FQuoteText.Font.Size := 10;
  FQuoteText.Font.Style := [fsBold];

  FPreviewCard := NewPanel(FHeader, alTop);
  FPreviewCard.Top := 1500;
  FPreviewCard.AlignWithMargins := True;
  FPreviewCard.Margins.SetBounds(0, S(6), 0, 0);
  FPreviewCard.Padding.SetBounds(S(6), S(6), S(6), S(6));
  FPreviewCard.Visible := False;
  FPreview := TImage.Create(Self);
  FPreview.Parent := FPreviewCard;
  FPreview.Align := alClient;
  FPreview.Proportional := True;
  FPreview.Stretch := True;
  FPreview.Center := True;

  FLoading := TPaintBox.Create(Self);
  FLoading.Parent := Self;
  FLoading.Top := 2000;
  FLoading.Align := alTop;
  FLoading.Height := S(3);
  FLoading.OnPaint := LoadingPaint;
  FLoadingTimer := TTimer.Create(Self);
  FLoadingTimer.Enabled := False;
  FLoadingTimer.Interval := 25;
  FLoadingTimer.OnTimer := LoadingTick;

  FBody := NewPanel(Self, alClient);
  FBody.Padding.SetBounds(S(20), S(10), S(12), S(4));

  FAnswer := TRichEdit.Create(Self);
  FAnswer.Parent := FBody;
  FAnswer.Align := alClient;
  FAnswer.BorderStyle := bsNone;
  FAnswer.ReadOnly := True;
  FAnswer.PlainText := False;
  FAnswer.ScrollBars := ssVertical;
  FAnswer.WantReturns := False;
  FAnswer.HideSelection := True;
  // Read-only text: no blinking caret.
  FAnswer.OnEnter := AnswerHideCaret;
  FAnswer.OnMouseUp := AnswerMouseUp;
  FAnswer.OnKeyUp := AnswerKeyUp;

  FCopyTimer := TTimer.Create(Self);
  FCopyTimer.Enabled := False;
  FCopyTimer.Interval := 1500;
  FCopyTimer.OnTimer := CopyTimerTick;
end;

procedure TExplainWindow.CreateWnd;
begin
  inherited;
  ApplyWindowFrame;
end;

procedure TExplainWindow.ApplyWindowFrame;
begin
  if HandleAllocated then
    ApplyWindowChrome(Handle, FTheme, FTheme.Back);
end;

procedure TExplainWindow.ApplyTheme;
begin
  FTheme := CurrentUiTheme;
  Color := FTheme.Back;
  FHeader.Color := FTheme.Back;
  FBody.Color := FTheme.Back;
  FFooter.Color := FTheme.Footer;
  FHint.Font.Color := FTheme.Muted;
  FQuote.Color := FTheme.Card;
  FQuoteBar.Color := FTheme.Accent;
  FQuoteText.Font.Color := FTheme.Text;
  FPreviewCard.Color := FTheme.Card;
  FAnswer.Color := FTheme.Back;
  FStatus.Font.Color := FTheme.Muted;
  FCopy.Theme := FTheme;
  FRead.Theme := FTheme;
  FTranslate.Theme := FTheme;
  FClose.Theme := FTheme;
  FCopy.Font.Assign(Font);
  FRead.Font.Assign(Font);
  FTranslate.Font.Assign(Font);
  FClose.Font.Assign(Font);
  FCopy.Invalidate;
  FRead.Invalidate;
  FTranslate.Invalidate;
  FClose.Invalidate;
  ApplyWindowFrame;
  // Scroll bar of the answer in the colours of the theme (Windows 10 1809+).
  if FAnswer.HandleAllocated then
  begin
    if FTheme.Dark then
      SetWindowTheme(FAnswer.Handle, 'DarkMode_Explorer', nil)
    else
      SetWindowTheme(FAnswer.Handle, 'Explorer', nil);
    SetWindowPos(FAnswer.Handle, 0, 0, 0, 0, 0, SWP_NOMOVE or SWP_NOSIZE or SWP_NOZORDER or
      SWP_FRAMECHANGED);
  end;
end;

procedure TExplainWindow.LayoutQuote;
var
  R: TRect;
  TextHeight, MaxHeight: Integer;
begin
  // The quote card is as high as its text, at most four lines.
  R := Rect(0, 0, Max(S(100), FQuote.Width - FQuoteBar.Width - S(24)), 0);
  FQuoteText.Canvas.Font.Assign(FQuoteText.Font);
  DrawText(FQuoteText.Canvas.Handle, PChar(FQuoteText.Caption), -1, R,
    DT_CALCRECT or DT_WORDBREAK or DT_NOPREFIX);
  TextHeight := R.Height;
  MaxHeight := FQuoteText.Canvas.TextHeight('Ag') * 4;
  FQuote.Height := Min(TextHeight, MaxHeight) + S(16);
  FHeader.Height := FHint.Height + FQuote.Height + S(6) + FHeader.Padding.Top +
    FHeader.Padding.Bottom;
end;

procedure TExplainWindow.LayoutPreview;
var
  Inner, PreviewHeight: Integer;
begin
  // The picture at its size when it fits, otherwise scaled down; at most
  // about half of the window.
  Inner := Max(S(60), FPreviewCard.Width - FPreviewCard.Padding.Left - FPreviewCard.Padding.Right);
  PreviewHeight := FImageHeight;
  if FImageWidth > Inner then
    PreviewHeight := MulDiv(FImageHeight, Inner, FImageWidth);
  PreviewHeight := EnsureRange(PreviewHeight, S(24), Max(S(80), ClientHeight * 45 div 100));
  FPreview.Stretch := (FImageWidth > Inner) or (FImageHeight > PreviewHeight);
  FPreviewCard.Height := PreviewHeight + FPreviewCard.Padding.Top + FPreviewCard.Padding.Bottom;
  FHeader.Height := FHint.Height + FPreviewCard.Height + S(6) + FHeader.Padding.Top +
    FHeader.Padding.Bottom;
end;

procedure TExplainWindow.AnswerHideCaret(Sender: TObject);
begin
  HideCaret(FAnswer.Handle);
end;

procedure TExplainWindow.AnswerMouseUp(Sender: TObject; Button: TMouseButton;
  Shift: TShiftState; X, Y: Integer);
begin
  HideCaret(FAnswer.Handle);
end;

procedure TExplainWindow.AnswerKeyUp(Sender: TObject; var Key: Word; Shift: TShiftState);
begin
  HideCaret(FAnswer.Handle);
end;

procedure TExplainWindow.FormResize(Sender: TObject);
begin
  if FImageMode and Assigned(FPreviewCard) then
    LayoutPreview
  else if Assigned(FQuote) then
    LayoutQuote;
end;

procedure TExplainWindow.SetLoading(Value: Boolean);
begin
  FLoadingPos := 0;
  FLoadingTimer.Enabled := Value;
  FLoading.Invalidate;
end;

procedure TExplainWindow.LoadingTick(Sender: TObject);
begin
  Inc(FLoadingPos, S(6));
  if FLoadingPos > FLoading.Width + FLoading.Width div 3 then
    FLoadingPos := 0;
  FLoading.Invalidate;
end;

procedure TExplainWindow.LoadingPaint(Sender: TObject);
var
  Segment: Integer;
begin
  FLoading.Canvas.Brush.Color := FTheme.Back;
  FLoading.Canvas.FillRect(FLoading.ClientRect);
  if not FLoadingTimer.Enabled then
    Exit;
  // An accent segment running from left to right.
  Segment := FLoading.Width div 3;
  FLoading.Canvas.Brush.Color := FTheme.Accent;
  FLoading.Canvas.FillRect(Rect(FLoadingPos - Segment, 0, FLoadingPos, FLoading.Height));
end;

procedure TExplainWindow.SetParagraphSpacing;
begin
  SetRichEditSpacing(FAnswer);
end;

procedure TExplainWindow.RenderPlain(const Text: string; Color: TColor; Italic: Boolean);
begin
  FAnswer.Lines.BeginUpdate;
  try
    FAnswer.Clear;
    FAnswer.SelStart := 0;
    FAnswer.SelAttributes.Name := FFontName;
    FAnswer.SelAttributes.Size := 10;
    FAnswer.SelAttributes.Color := Color;
    if Italic then
      FAnswer.SelAttributes.Style := [fsItalic]
    else
      FAnswer.SelAttributes.Style := [];
    FAnswer.SelText := Text;
    SetParagraphSpacing;
  finally
    FAnswer.Lines.EndUpdate;
  end;
end;

procedure TExplainWindow.RenderAnswer(const Markdown: string);
begin
  RenderMarkdown(FAnswer, Markdown, FTheme, FFontName);
end;

procedure TExplainWindow.PlaceNearCursor;
var
  Cursor: TPoint;
  Work: TRect;
begin
  // Next to the mouse pointer, inside the work area of its monitor.
  GetCursorPos(Cursor);
  Work := Screen.MonitorFromPoint(Cursor).WorkareaRect;
  Left := Cursor.X + S(16);
  Top := Cursor.Y + S(16);
  if Left + Width > Work.Right then
    Left := Work.Right - Width;
  if Top + Height > Work.Bottom then
    Top := Cursor.Y - Height - S(16);
  if Left < Work.Left then
    Left := Work.Left;
  if Top < Work.Top then
    Top := Work.Top;
end;

procedure TExplainWindow.PlaceForImage(const Area: TRect);
var
  Anchor: TRect;
  Monitor: TMonitor;
  Work: TRect;
  Gap, PPI, W, H, X, Y: Integer;
begin
  if Area.IsEmpty then
  begin
    GetCursorPos(Anchor.TopLeft);
    Anchor.BottomRight := Anchor.TopLeft;
  end
  else
    Anchor := Area;
  // The monitor with the larger part of the area.
  Monitor := Screen.MonitorFromRect(Anchor, mdNearest);
  Work := Monitor.WorkareaRect;
  // Pixels of that monitor: its scale may differ from the primary one.
  PPI := Monitor.PixelsPerInch;
  Gap := MulDiv(12, PPI, 96);
  // Four buttons and the engine name in the footer need about 640 pixels.
  W := Min(Max(MulDiv(640, PPI, 96), Min(FImageWidth + MulDiv(52, PPI, 96),
    MulDiv(900, PPI, 96))), Work.Width - 2 * Gap);
  H := Min(MulDiv(560, PPI, 96), Work.Height - 2 * Gap);
  ClientWidth := W;
  ClientHeight := H;
  W := Width;
  H := Height;
  // Below the area, above it, to the right, to the left, else centred.
  X := EnsureRange(Anchor.Left, Work.Left, Work.Right - W);
  if Anchor.Bottom + Gap + H <= Work.Bottom then
    Y := Anchor.Bottom + Gap
  else if Anchor.Top - Gap - H >= Work.Top then
    Y := Anchor.Top - Gap - H
  else
  begin
    Y := EnsureRange(Anchor.Top, Work.Top, Work.Bottom - H);
    if Anchor.Right + Gap + W <= Work.Right then
      X := Anchor.Right + Gap
    else if Anchor.Left - Gap - W >= Work.Left then
      X := Anchor.Left - Gap - W
    else
    begin
      X := Work.Left + (Work.Width - W) div 2;
      Y := Work.Top + (Work.Height - H) div 2;
    end;
  end;
  SetBounds(Max(Work.Left, X), Max(Work.Top, Y), W, H);
end;

procedure TExplainWindow.StartImage(Image: TBitmap; const Engine: string; const Area: TRect);
begin
  ApplyTheme;
  FImageMode := True;
  FQuote.Visible := False;
  FPreviewCard.Visible := True;
  FPreview.Picture.Assign(Image);
  FImageWidth := Image.Width;
  FImageHeight := Image.Height;
  Caption := T('Текст на изображении', 'Text in image');
  FHint.Caption := T('Выделенная область', 'Selected area');
  FCopy.Caption := T('Копировать', 'Copy');
  FRead.Caption := T('Прочитать', 'Read aloud');
  FTranslate.Caption := T('Перевести', 'Translate');
  FClose.Caption := T('Закрыть', 'Close');
  FCopy.Enabled := False;
  FRead.Enabled := False;
  FTranslate.Enabled := False;
  FStatus.Caption := Engine;
  FPlainAnswer := '';
  RenderPlain(T('Распознаю текст…', 'Recognizing the text…'), FTheme.Muted, True);
  SetLoading(True);
  PlaceForImage(Area);
  Show;
  // Moved to a monitor with another scale, the VCL has rescaled the window
  // meanwhile: the size and the place once more, in its pixels.
  PlaceForImage(Area);
  LayoutPreview;
  if FAnswer.CanFocus then
  begin
    ActiveControl := FAnswer;
    HideCaret(FAnswer.Handle);
  end;
  SetForegroundWindow(Handle);
end;

procedure TExplainWindow.StartQuestion(const Text, Service: string);
var
  Line: string;
begin
  ApplyTheme;
  FImageMode := False;
  FPreviewCard.Visible := False;
  FPreview.Picture := nil;
  FQuote.Visible := True;
  Caption := T('Объяснение', 'Explanation');
  FHint.Caption := T('Вы выделили', 'You selected');
  FCopy.Caption := T('Копировать', 'Copy');
  FRead.Caption := T('Прочитать', 'Read aloud');
  FTranslate.Caption := T('Перевести', 'Translate');
  FClose.Caption := T('Закрыть', 'Close');
  FCopy.Enabled := False;
  FRead.Enabled := False;
  FTranslate.Enabled := False;
  Line := Trim(StringReplace(StringReplace(Text, #13, ' ', [rfReplaceAll]), #10, ' ',
    [rfReplaceAll]));
  if Length(Line) > 300 then
    Line := Copy(Line, 1, 300) + '…';
  FQuoteText.Caption := Line;
  FStatus.Caption := Service;
  FPlainAnswer := '';
  RenderPlain(T('Думаю над ответом…', 'Thinking about the answer…'), FTheme.Muted, True);
  SetLoading(True);
  PlaceNearCursor;
  Show;
  LayoutQuote;
  // The answer has the focus (scrolling with the keyboard), not a button.
  if FAnswer.CanFocus then
  begin
    ActiveControl := FAnswer;
    HideCaret(FAnswer.Handle);
  end;
  // A background program may not take the focus; the window is topmost anyway.
  SetForegroundWindow(Handle);
end;

procedure TExplainWindow.ShowAnswer(const Answer: string; ElapsedMS: Cardinal);
begin
  SetLoading(False);
  if FImageMode then
  begin
    // Recognized text (or its translation) as it is, not Markdown.
    FPlainAnswer := Answer;
    RenderPlain(Answer, FTheme.Text, False);
  end
  else
  begin
    FPlainAnswer := MarkdownToPlainText(Answer);
    RenderAnswer(Answer);
  end;
  FCopy.Enabled := True;
  FRead.Enabled := FPlainAnswer <> '';
  FTranslate.Enabled := FPlainAnswer <> '';
  FStatus.Caption := FStatus.Caption + Format(T(' · %.1f с', ' · %.1f s'), [ElapsedMS / 1000]);
end;

procedure TExplainWindow.ShowError(const Text: string);
begin
  SetLoading(False);
  FPlainAnswer := '';
  RenderPlain('⚠  ' + Text, FTheme.Error, False);
  FCopy.Enabled := False;
  FRead.Enabled := False;
  FTranslate.Enabled := False;
end;

procedure TExplainWindow.CopyClick(Sender: TObject);
begin
  if FPlainAnswer = '' then
    Exit;
  Clipboard.AsText := FPlainAnswer;
  FCopy.Caption := T('Скопировано ✓', 'Copied ✓');
  FCopyTimer.Enabled := False;
  FCopyTimer.Enabled := True;
end;

procedure TExplainWindow.ReadClick(Sender: TObject);
begin
  if (FPlainAnswer <> '') and Assigned(FOnRead) then
    FOnRead(Self, FPlainAnswer);
end;

procedure TExplainWindow.TranslateClick(Sender: TObject);
begin
  if (FPlainAnswer <> '') and Assigned(FOnTranslate) then
    FOnTranslate(Self, FPlainAnswer);
end;

procedure TExplainWindow.CopyTimerTick(Sender: TObject);
begin
  FCopyTimer.Enabled := False;
  FCopy.Caption := T('Копировать', 'Copy');
end;

procedure TExplainWindow.CloseClick(Sender: TObject);
begin
  SetLoading(False);
  Hide;
end;

procedure TExplainWindow.FormKeyDown(Sender: TObject; var Key: Word; Shift: TShiftState);
begin
  if Key = VK_ESCAPE then
  begin
    SetLoading(False);
    Hide;
    Key := 0;
  end;
end;

end.
