{ Keep the original inbound name across upgrades. Each OBS copy has its own pair. }
const
  FirewallGroup = 'ElkaSoft VBAN Stream';
  PrivateProfile = 2;
  ProtocolUDP = 17;
  DirectionIn = 1;
  DirectionOut = 2;
  ActionAllow = 1;

function PortNumber(Value: String): Integer;
var
  I: Integer;
begin
  Result := 0;
  if (Length(Value) < 1) or (Length(Value) > 5) then Exit;
  for I := 1 to Length(Value) do
    if (Value[I] < '0') or (Value[I] > '9') then Exit;
  Result := StrToIntDef(Value, 0);
  if Result > 65535 then Result := 0;
end;

{ A single port in an unattended install selects both endpoints. }
procedure SplitPortRange(Value: String; var FirstPort, LastPort: String);
var
  Separator: Integer;
begin
  Separator := Pos('-', Value);
  if Separator = 0 then begin
    FirstPort := Value;
    LastPort := Value;
  end else begin
    FirstPort := Copy(Value, 1, Separator - 1);
    LastPort := Copy(Value, Separator + 1, Length(Value));
  end;
end;

function PortRange(FirstPort, LastPort: String): String;
var
  LowPort, HighPort: Integer;
begin
  Result := '';
  LowPort := PortNumber(FirstPort);
  HighPort := PortNumber(LastPort);
  if (LowPort = 0) or (HighPort < LowPort) then Exit;
  Result := IntToStr(LowPort);
  if HighPort > LowPort then Result := Result + '-' + IntToStr(HighPort);
end;

function FirewallName(Exe: String; Direction: Integer): String;
begin
  if Direction = DirectionIn then Result := 'VBAN Stream - OBS ('
  else if Direction = DirectionOut then Result := 'VBAN Stream - OBS outbound ('
  else RaiseException('Invalid firewall direction.');
  Result := Result + Copy(GetSHA256OfUnicodeString(Lowercase(ExpandFileName(Exe))), 1, 16) + ')';
end;

function FirewallRuleCount(Name: String): Integer;
var
  Service, Matches: Variant;
begin
  { Item throws on a missing rule and on access errors. Count first so we
    never mistake an error for absence or edit a duplicated display name.
    Name contains only a fixed prefix and hexadecimal characters. }
  Service := CreateOleObject('WbemScripting.SWbemLocator');
  Service := Service.ConnectServer('', 'root\StandardCimv2');
  Matches := Service.ExecQuery('SELECT DisplayName FROM MSFT_NetFirewallRule ' +
    'WHERE DisplayName = ''' + Name + '''');
  Result := Matches.Count;
end;

procedure SetRulePorts(Rule: Variant; Direction: Integer; Ports: String);
var
  FirstPort, LastPort: String;
begin
  SplitPortRange(Ports, FirstPort, LastPort);
  if (Ports = '') or (PortRange(FirstPort, LastPort) <> Ports) then
    RaiseException('Invalid firewall port range.');
  if Direction = DirectionIn then Rule.LocalPorts := Ports
  else if Direction = DirectionOut then Rule.RemotePorts := Ports
  else RaiseException('Invalid firewall direction.');
end;

function NewFirewallRule(Exe: String; Direction: Integer; Ports: String): Variant;
var
  Rule: Variant;
begin
  Rule := CreateOleObject('HNetCfg.FWRule');
  Rule.Name := FirewallName(Exe, Direction);
  Rule.Grouping := FirewallGroup;
  if Direction = DirectionIn then
    Rule.Description := 'VBAN Stream audio and video inputs for ' + Exe
  else
    Rule.Description := 'VBAN Stream outputs and mouse control for ' + Exe;
  Rule.ApplicationName := Exe;
  Rule.Direction := Direction;
  Rule.Protocol := ProtocolUDP;
  SetRulePorts(Rule, Direction, Ports);
  Rule.RemoteAddresses := 'LocalSubnet';
  Rule.Profiles := PrivateProfile;
  Rule.EdgeTraversal := False;
  Rule.Action := ActionAllow;
  Rule.Enabled := True;
  Result := Rule;
end;

procedure ChangeExistingRule(Rules: Variant; Exe: String; Direction: Integer;
  Ports: String; RemoveRule: Boolean);
var
  Rule: Variant;
  Name: String;
begin
  Name := FirewallName(Exe, Direction);
  Rule := Rules.Item(Name);
  if (Rule.Grouping <> FirewallGroup) or
     (CompareText(Rule.ApplicationName, Exe) <> 0) or
     (Rule.Direction <> Direction) or (Rule.Protocol <> ProtocolUDP) or
     (Rule.Profiles <> PrivateProfile) or (Rule.Action <> ActionAllow) or
     (CompareText(Rule.RemoteAddresses, 'LocalSubnet') <> 0) or
     (Rule.LocalAddresses <> '*') or
     ((Direction = DirectionIn) and (Rule.RemotePorts <> '*')) or
     ((Direction = DirectionOut) and (Rule.LocalPorts <> '*')) or
     (Rule.EdgeTraversal = True) then
    RaiseException('The existing rule has different settings. Check it in Windows Firewall.');
  if RemoveRule then begin
    Rules.Remove(Name);
    Log('Removed firewall rule: ' + Name);
  end else begin
    SetRulePorts(Rule, Direction, Ports);
    Rule.Enabled := True;
    Log('Updated firewall rule: ' + Name + ', UDP ' + Ports);
  end;
end;

procedure ApplyFirewallChange(Exe: String; Direction: Integer; Ports: String; RemoveRule: Boolean);
var
  Policy, Rules, Rule: Variant;
  Name: String;
  Matches: Integer;
begin
  Name := FirewallName(Exe, Direction);
  Matches := FirewallRuleCount(Name);
  if Matches > 1 then
    RaiseException('More than one firewall rule has this name. Check the rules manually.');
  if (Matches = 0) and RemoveRule then Exit;
  Policy := CreateOleObject('HNetCfg.FwPolicy2');
  Rules := Policy.Rules;
  if Matches = 1 then
    ChangeExistingRule(Rules, Exe, Direction, Ports, RemoveRule)
  else begin
    Rule := NewFirewallRule(Exe, Direction, Ports);
    Rules.Add(Rule);
    Log('Added firewall rule: ' + Name + ', UDP ' + Ports);
  end;
end;
