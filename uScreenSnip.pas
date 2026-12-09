unit uScreenSnip;

// "Recognize on screen": every monitor is frozen (one screenshot of the whole
// virtual screen shown in a topmost window per monitor, dimmed), the user
// drags a rectangle (it may cross monitors), the area becomes a bitmap and
// the live screens come back.  Esc or the right button cancels.
// The process is per-monitor DPI aware: all coordinates are physical pixels.

interface

uses
  Winapi.Windows, Winapi.Messages, System.SysUtils, System.Classes, System.Types,
  System.Math, Vcl.Controls, Vcl.Forms, Vcl.Graphics;

type
  // Area = nil when cancelled; the handler owns the bitmap.
  TSnipDoneEvent = procedure(Sender: TObject; Area: TBitmap; const ScreenRect: TRect) of object;

  TScreenSnip = class;

  TSnipOverlay = class(TCustomForm)
  private
    FOwnerSnip: TScreenSnip;
    FMonitorRect: TRect;
    procedure WMEraseBkgnd(var Message: TWMEraseBkgnd); message WM_ERASEBKGND;
    procedure WMDpiChanged(var Message: TMessage); message WM_DPICHANGED;
    procedure WMMouseActivate(var Message: TWMMouseActivate); message WM_MOUSEACTIVATE;
  protected
    procedure CreateParams(var Params: TCreateParams); override;
    procedure Paint; override;
    procedure MouseDown(Button: TMouseButton; Shift: TShiftState; X, Y: Integer); override;
    procedure MouseMove(Shift: TShiftState; X, Y: Integer); override;
    procedure MouseUp(Button: TMouseButton; Shift: TShiftState; X, Y: Integer); override;
    procedure KeyDown(var Key: Word; Shift: TShiftState); override;
  public
    constructor CreateOverlay(ASnip: TScreenSnip; const MonitorRect: TRect);
  end;

  TScreenSnip = class(TComponent)
  private
    FShot: TBitmap;            // the virtual screen as it was
    FDim: TBitmap;             // the same, darkened
    FOrigin: TPoint;           // the top left of the virtual screen
    FOverlays: TArray<TSnipOverlay>;
    FDragging: Boolean;
    FStart, FCurrent: TPoint;  // screen coordinates
    FAccent: TColor;
    FHint: string;
    FOnDone: TSnipDoneEvent;
    function Selection: TRect;
    procedure InvalidateArea(const OldSel, NewSel: TRect);
    procedure Finish(Accept: Boolean);
    procedure CloseOverlays;
  public
    destructor Destroy; override;
    // Freezes the screens and waits for the selection; False when it is
    // already active or the screenshot failed.
    function Start(Accent: TColor; const Hint: string): Boolean;
    procedure Cancel;
    function Active: Boolean;
    property OnDone: TSnipDoneEvent read FOnDone write FOnDone;
  end;

implementation

uses
  Winapi.MultiMon;

const
  CAPTUREBLT = $40000000;
  MIN_SIZE = 4;
  DIM_ALPHA = 120;   // 0..255 of black over the frozen screen

{ TSnipOverlay }

constructor TSnipOverlay.CreateOverlay(ASnip: TScreenSnip; const MonitorRect: TRect);
begin
  CreateNew(nil);
  FOwnerSnip := ASnip;
  FMonitorRect := MonitorRect;
  BorderStyle := bsNone;
  FormStyle := fsStayOnTop;
  Position := poDesigned;
  Cursor := crCross;
  DoubleBuffered := True;
  KeyPreview := True;
  BoundsRect := MonitorRect;
end;

procedure TSnipOverlay.CreateParams(var Params: TCreateParams);
begin
  inherited;
  Params.Style := WS_POPUP;
  Params.ExStyle := Params.ExStyle or WS_EX_TOOLWINDOW or WS_EX_TOPMOST;
  Params.WndParent := 0;
end;

procedure TSnipOverlay.WMEraseBkgnd(var Message: TWMEraseBkgnd);
begin
  Message.Result := 1;
end;

procedure TSnipOverlay.WMDpiChanged(var Message: TMessage);
begin
  // Pixels of the screenshot: the window keeps the monitor rectangle and is
  // never rescaled by the VCL.
  Message.Result := 0;
end;

procedure TSnipOverlay.WMMouseActivate(var Message: TWMMouseActivate);
begin
  Message.Result := MA_ACTIVATE;
end;

procedure TSnipOverlay.Paint;
var
  Snip: TScreenSnip;
  Sel, Local, Clip: TRect;
  SrcX, SrcY: Integer;
  SizeText: string;
  TextSize: TSize;
  LabelRect: TRect;
begin
  Snip := FOwnerSnip;
  if (Snip = nil) or (Snip.FShot = nil) then
    Exit;
  Clip := Canvas.ClipRect;
  SrcX := FMonitorRect.Left - Snip.FOrigin.X;
  SrcY := FMonitorRect.Top - Snip.FOrigin.Y;
  // The dimmed frozen screen ...
  BitBlt(Canvas.Handle, Clip.Left, Clip.Top, Clip.Width, Clip.Height,
    Snip.FDim.Canvas.Handle, SrcX + Clip.Left, SrcY + Clip.Top, SRCCOPY);
  Sel := Snip.Selection;
  if Snip.FDragging and not Sel.IsEmpty then
  begin
    // ... the selection as bright as it was ...
    Local := Sel;
    Local.Offset(-FMonitorRect.Left, -FMonitorRect.Top);
    BitBlt(Canvas.Handle, Local.Left, Local.Top, Local.Width, Local.Height,
      Snip.FShot.Canvas.Handle, SrcX + Local.Left, SrcY + Local.Top, SRCCOPY);
    Canvas.Brush.Style := bsClear;
    Canvas.Pen.Color := Snip.FAccent;
    Canvas.Pen.Width := 2;
    Canvas.Rectangle(Local.Left - 1, Local.Top - 1, Local.Right + 1, Local.Bottom + 1);
    // ... and its size.
    SizeText := Format('%d × %d', [Sel.Width, Sel.Height]);
    Canvas.Font.Name := 'Segoe UI';
    Canvas.Font.Height := -MulDiv(12, GetDpiForWindow(Handle), 96);
    TextSize := Canvas.TextExtent(SizeText);
    LabelRect := Rect(Local.Left, Local.Top - TextSize.cy - 8, Local.Left + TextSize.cx + 12,
      Local.Top - 2);
    if LabelRect.Top < 0 then
      LabelRect.Offset(0, Local.Height + TextSize.cy + 12);
    Canvas.Brush.Style := bsSolid;
    Canvas.Brush.Color := Snip.FAccent;
    Canvas.FillRect(LabelRect);
    Canvas.Font.Color := clWhite;
    Canvas.Brush.Style := bsClear;
    Canvas.TextOut(LabelRect.Left + 6, LabelRect.Top + 2, SizeText);
  end
  else if Snip.FHint <> '' then
  begin
    // The hint in the top centre of every monitor until a drag starts.
    Canvas.Font.Name := 'Segoe UI';
    Canvas.Font.Height := -MulDiv(15, GetDpiForWindow(Handle), 96);
    TextSize := Canvas.TextExtent(Snip.FHint);
    LabelRect := Rect((ClientWidth - TextSize.cx) div 2 - 16, 24,
      (ClientWidth + TextSize.cx) div 2 + 16, 24 + TextSize.cy + 16);
    Canvas.Brush.Style := bsSolid;
    Canvas.Brush.Color := RGB(32, 32, 32);
    Canvas.Pen.Color := Snip.FAccent;
    Canvas.Pen.Width := 1;
    Canvas.RoundRect(LabelRect.Left, LabelRect.Top, LabelRect.Right, LabelRect.Bottom, 12, 12);
    Canvas.Font.Color := clWhite;
    Canvas.Brush.Style := bsClear;
    Canvas.TextOut(LabelRect.Left + 16, LabelRect.Top + 8, Snip.FHint);
  end;
end;

procedure TSnipOverlay.MouseDown(Button: TMouseButton; Shift: TShiftState; X, Y: Integer);
var
  P: TPoint;
begin
  inherited;
  if FOwnerSnip = nil then
    Exit;
  if Button = mbRight then
  begin
    FOwnerSnip.Cancel;
    Exit;
  end;
  if Button <> mbLeft then
    Exit;
  GetCursorPos(P);
  FOwnerSnip.FStart := P;
  FOwnerSnip.FCurrent := P;
  FOwnerSnip.FDragging := True;
  // The drag may leave this monitor.
  SetCapture(Handle);
  FOwnerSnip.InvalidateArea(TRect.Empty, TRect.Empty);
end;

procedure TSnipOverlay.MouseMove(Shift: TShiftState; X, Y: Integer);
var
  P: TPoint;
  OldSel: TRect;
begin
  inherited;
  if (FOwnerSnip = nil) or not FOwnerSnip.FDragging then
    Exit;
  GetCursorPos(P);
  if P = FOwnerSnip.FCurrent then
    Exit;
  OldSel := FOwnerSnip.Selection;
  FOwnerSnip.FCurrent := P;
  FOwnerSnip.InvalidateArea(OldSel, FOwnerSnip.Selection);
end;

procedure TSnipOverlay.MouseUp(Button: TMouseButton; Shift: TShiftState; X, Y: Integer);
var
  P: TPoint;
  Sel: TRect;
begin
  inherited;
  if (FOwnerSnip = nil) or (Button <> mbLeft) or not FOwnerSnip.FDragging then
    Exit;
  ReleaseCapture;
  GetCursorPos(P);
  FOwnerSnip.FCurrent := P;
  Sel := FOwnerSnip.Selection;
  if (Sel.Width < MIN_SIZE) or (Sel.Height < MIN_SIZE) then
  begin
    // A click, not a rectangle: the user selects again.
    FOwnerSnip.FDragging := False;
    FOwnerSnip.InvalidateArea(TRect.Empty, TRect.Empty);
    Exit;
  end;
  FOwnerSnip.Finish(True);
end;

procedure TSnipOverlay.KeyDown(var Key: Word; Shift: TShiftState);
begin
  inherited;
  if (Key = VK_ESCAPE) and (FOwnerSnip <> nil) then
  begin
    Key := 0;
    FOwnerSnip.Cancel;
  end;
end;

{ TScreenSnip }

type
  TRectList = TArray<TRect>;
  PRectList = ^TRectList;

function EnumMonitorProc(Monitor: HMONITOR; DC: HDC; R: PRect; Data: LPARAM): BOOL; stdcall;
var
  MI: TMonitorInfo;
begin
  MI.cbSize := SizeOf(MI);
  if GetMonitorInfo(Monitor, @MI) then
    PRectList(Data)^ := PRectList(Data)^ + [MI.rcMonitor];
  Result := True;
end;

destructor TScreenSnip.Destroy;
begin
  CloseOverlays;
  FreeAndNil(FShot);
  FreeAndNil(FDim);
  inherited;
end;

function TScreenSnip.Active: Boolean;
begin
  Result := FOverlays <> nil;
end;

function TScreenSnip.Selection: TRect;
begin
  Result := Rect(Min(FStart.X, FCurrent.X), Min(FStart.Y, FCurrent.Y),
    Max(FStart.X, FCurrent.X), Max(FStart.Y, FCurrent.Y));
  // Inside the screenshot.
  Result.Intersect(Rect(FOrigin.X, FOrigin.Y, FOrigin.X + FShot.Width, FOrigin.Y + FShot.Height));
end;

function TScreenSnip.Start(Accent: TColor; const Hint: string): Boolean;
var
  ScreenDC: HDC;
  VX, VY, VW, VH: Integer;
  Black: TBitmap;
  Blend: TBlendFunction;
  I: Integer;
  Overlay: TSnipOverlay;
  Monitors: TArray<TRect>;
  P: TPoint;
begin
  Result := False;
  if Active then
    Exit;
  FAccent := Accent;
  FHint := Hint;
  FDragging := False;
  VX := GetSystemMetrics(SM_XVIRTUALSCREEN);
  VY := GetSystemMetrics(SM_YVIRTUALSCREEN);
  VW := GetSystemMetrics(SM_CXVIRTUALSCREEN);
  VH := GetSystemMetrics(SM_CYVIRTUALSCREEN);
  if (VW <= 0) or (VH <= 0) then
    Exit;
  FOrigin := Point(VX, VY);
  FreeAndNil(FShot);
  FreeAndNil(FDim);
  FShot := TBitmap.Create;
  FShot.PixelFormat := pf24bit;
  FShot.SetSize(VW, VH);
  ScreenDC := GetDC(0);
  try
    if not BitBlt(FShot.Canvas.Handle, 0, 0, VW, VH, ScreenDC, VX, VY, SRCCOPY or CAPTUREBLT) then
    begin
      FreeAndNil(FShot);
      Exit;
    end;
  finally
    ReleaseDC(0, ScreenDC);
  end;
  FDim := TBitmap.Create;
  FDim.Assign(FShot);
  FDim.PixelFormat := pf24bit;
  Black := TBitmap.Create;
  try
    Black.PixelFormat := pf24bit;
    Black.SetSize(1, 1);
    Black.Canvas.Pixels[0, 0] := clBlack;
    Blend.BlendOp := AC_SRC_OVER;
    Blend.BlendFlags := 0;
    Blend.SourceConstantAlpha := DIM_ALPHA;
    Blend.AlphaFormat := 0;
    Winapi.Windows.AlphaBlend(FDim.Canvas.Handle, 0, 0, VW, VH, Black.Canvas.Handle, 0, 0, 1, 1,
      Blend);
  finally
    Black.Free;
  end;

  Monitors := nil;
  EnumDisplayMonitors(0, nil, @EnumMonitorProc, LPARAM(@Monitors));
  if Monitors = nil then
    Monitors := [Rect(VX, VY, VX + VW, VY + VH)];
  for I := 0 to High(Monitors) do
  begin
    Overlay := TSnipOverlay.CreateOverlay(Self, Monitors[I]);
    FOverlays := FOverlays + [Overlay];
  end;
  for Overlay in FOverlays do
  begin
    Overlay.Show;
    SetWindowPos(Overlay.Handle, HWND_TOPMOST, Overlay.FMonitorRect.Left, Overlay.FMonitorRect.Top,
      Overlay.FMonitorRect.Width, Overlay.FMonitorRect.Height, SWP_SHOWWINDOW);
  end;
  // The overlay under the pointer takes the keyboard (Esc).
  GetCursorPos(P);
  for Overlay in FOverlays do
    if Overlay.FMonitorRect.Contains(P) then
    begin
      SetForegroundWindow(Overlay.Handle);
      if Overlay.CanFocus then
        Overlay.SetFocus;
    end;
  Result := True;
end;

procedure TScreenSnip.InvalidateArea(const OldSel, NewSel: TRect);
var
  Overlay: TSnipOverlay;
  Area, Local: TRect;
  Margin: Integer;
begin
  if OldSel.IsEmpty or NewSel.IsEmpty then
  begin
    // The hint appears or disappears: everything.
    for Overlay in FOverlays do
      Overlay.Invalidate;
    Exit;
  end;
  Area := TRect.Union(OldSel, NewSel);
  // The border and the size label above or below the rectangle.
  Margin := 64;
  Area.Inflate(Margin, Margin);
  Area.Right := Max(Area.Right, Area.Left + 320);
  for Overlay in FOverlays do
  begin
    Local := Area;
    if not Local.IntersectsWith(Overlay.FMonitorRect) then
      Continue;
    Local.Offset(-Overlay.FMonitorRect.Left, -Overlay.FMonitorRect.Top);
    InvalidateRect(Overlay.Handle, @Local, False);
  end;
end;

procedure TScreenSnip.CloseOverlays;
var
  Overlay: TSnipOverlay;
  Old: TArray<TSnipOverlay>;
begin
  Old := FOverlays;
  FOverlays := nil;
  for Overlay in Old do
  begin
    Overlay.FOwnerSnip := nil;
    Overlay.Hide;
  end;
  // Not from inside their own mouse handlers.
  if Old <> nil then
    TThread.ForceQueue(nil,
      procedure
      var
        O: TSnipOverlay;
      begin
        for O in Old do
          O.Free;
      end);
end;

procedure TScreenSnip.Finish(Accept: Boolean);
var
  Area: TBitmap;
  Sel: TRect;
begin
  if not Active then
    Exit;
  Area := nil;
  Sel := TRect.Empty;
  if Accept and FDragging then
  begin
    Sel := Selection;
    if (Sel.Width >= MIN_SIZE) and (Sel.Height >= MIN_SIZE) then
    begin
      Area := TBitmap.Create;
      Area.PixelFormat := pf24bit;
      Area.SetSize(Sel.Width, Sel.Height);
      BitBlt(Area.Canvas.Handle, 0, 0, Sel.Width, Sel.Height, FShot.Canvas.Handle,
        Sel.Left - FOrigin.X, Sel.Top - FOrigin.Y, SRCCOPY);
    end;
  end;
  FDragging := False;
  // The live screens come back before anything else happens.
  CloseOverlays;
  FreeAndNil(FShot);
  FreeAndNil(FDim);
  if Assigned(FOnDone) then
    FOnDone(Self, Area, Sel)
  else
    Area.Free;
end;

procedure TScreenSnip.Cancel;
begin
  Finish(False);
end;

end.
