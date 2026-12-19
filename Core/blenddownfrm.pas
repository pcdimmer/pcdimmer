unit blenddownfrm;

interface

uses
  Windows, Messages, SysUtils, Variants, Classes, Graphics, Controls, Forms,
  Dialogs, ExtCtrls, gnugettext;

type
  Tblenddown = class(TForm)
    blendfadein: TTimer;
    blendfadeout: TTimer;
    procedure blendfadeinTimer(Sender: TObject);
    procedure blendfadeoutTimer(Sender: TObject);
    procedure FormShow(Sender: TObject);
    procedure FormCreate(Sender: TObject);
  private
    { Private-Deklarationen }
  public
    { Public-Deklarationen }
    endalphablendvalue:integer;
    screenfaded:boolean;
  protected
    procedure CreateParams(var Params:TCreateParams); override;
  end;

var
  blenddown: Tblenddown;

implementation

{$R *.dfm}

procedure Tblenddown.CreateParams(var Params:TCreateParams);
begin
  inherited CreateParams(Params);

  // Das Fenster liegt bildschirmfüllend über allen anderen Fenstern. Der Stil für die Mausdurchlässigkeit muss
  // deshalb bei JEDER (Neu-)Erzeugung des Fensterhandles gesetzt werden (nicht nur in FormShow). Ansonsten fängt
  // das Fenster nach einem RecreateWnd sämtliche Mausklicks ab, während die Tastatur weiter funktioniert.
  Params.ExStyle:=Params.ExStyle or WS_EX_TRANSPARENT or WS_EX_LAYERED;
end;

procedure Tblenddown.blendfadeinTimer(Sender: TObject);
var
  NewValue:integer;
begin
  // Bildschirm schwarz färben (AlphaBlendValue ist ein Byte -> Überlauf verhindern)
  NewValue:=blenddown.AlphaBlendValue+10;
  if NewValue>endalphablendvalue then NewValue:=endalphablendvalue;
  if NewValue<0 then NewValue:=0;
  if NewValue>255 then NewValue:=255;
  blenddown.AlphaBlendValue:=NewValue;

  if NewValue>=endalphablendvalue then
  begin
    blendfadein.Enabled:=false;
    screenfaded:=true;
  end;
end;

procedure Tblenddown.blendfadeoutTimer(Sender: TObject);
begin
  // Bildschirm wieder erhellen
  if blenddown.AlphaBlendValue>20 then
    blenddown.AlphaBlendValue:=blenddown.AlphaBlendValue-20
  else
    blenddown.AlphaBlendValue:=0;

  if blenddown.AlphaBlendValue<=20 then
  begin
    blendfadeout.Enabled:=false;
    screenfaded:=false;
    close;
  end;
end;

procedure Tblenddown.FormShow(Sender: TObject);
begin
//  setWindowLong(Handle, GWL_EXSTYLE,
//    getWindowLong(Handle, GWL_EXSTYLE) or WS_EX_TRANSPARENT);
  setWindowLong(Handle, GWL_EXSTYLE,
    getWindowLong(Handle, GWL_EXSTYLE) or WS_EX_TRANSPARENT or WS_EX_LAYERED);
end;

procedure Tblenddown.FormCreate(Sender: TObject);
begin
  TranslateComponent(self);
end;

end.
