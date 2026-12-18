{ The rule name identifies one OBS executable, independent of port and plugin version. }
const
  FirewallGroup = 'ElkaSoft VBAN Stream';
  PrivateProfile = 2;
  ProtocolUDP = 17;
  DirectionIn = 1;
  ActionAllow = 1;

function ListenPort(Value: String): Integer;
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

function FirewallName(Exe: String): String;
begin
  Result := 'VBAN Stream - OBS (' +
    Copy(GetSHA256OfUnicodeString(Lowercase(ExpandFileName(Exe))), 1, 16) + ')';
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

function NewFirewallRule(Exe: String; Port: Integer): Variant;
var
  Rule: Variant;
begin
  Rule := CreateOleObject('HNetCfg.FWRule');
  Rule.Name := FirewallName(Exe);
  Rule.Grouping := FirewallGroup;
  Rule.Description := 'VBAN Stream audio and video inputs for ' + Exe;
  Rule.ApplicationName := Exe;
  Rule.Direction := DirectionIn;
  Rule.Protocol := ProtocolUDP;
  Rule.LocalPorts := IntToStr(Port);
  Rule.RemoteAddresses := 'LocalSubnet';
  Rule.Profiles := PrivateProfile;
  Rule.EdgeTraversal := False;
  Rule.Action := ActionAllow;
  Rule.Enabled := True;
  Result := Rule;
end;

procedure ChangeExistingRule(Rules: Variant; Exe: String; Port: Integer);
var
  Rule: Variant;
  Name: String;
begin
  Name := FirewallName(Exe);
  Rule := Rules.Item(Name);
  if (Rule.Grouping <> FirewallGroup) or
     (CompareText(Rule.ApplicationName, Exe) <> 0) or
     (Rule.Direction <> DirectionIn) or (Rule.Protocol <> ProtocolUDP) or
     (Rule.Profiles <> PrivateProfile) or (Rule.Action <> ActionAllow) or
     (CompareText(Rule.RemoteAddresses, 'LocalSubnet') <> 0) or
     (Rule.EdgeTraversal = True) then
    RaiseException('The existing rule has different settings. Check it in Windows Firewall.');
  if Port = 0 then begin
    Rules.Remove(Name);
    Log('Removed firewall rule: ' + Name);
  end else begin
    Rule.LocalPorts := IntToStr(Port);
    Rule.Enabled := True;
    Log('Updated firewall rule: ' + Name + ', UDP ' + IntToStr(Port));
  end;
end;

procedure ApplyFirewallChange(Exe: String; Port: Integer);
var
  Policy, Rules, Rule: Variant;
  Name: String;
  Matches: Integer;
begin
  Name := FirewallName(Exe);
  Matches := FirewallRuleCount(Name);
  if Matches > 1 then
    RaiseException('More than one firewall rule has this name. Check the rules manually.');
  if (Matches = 0) and (Port = 0) then Exit;
  Policy := CreateOleObject('HNetCfg.FwPolicy2');
  Rules := Policy.Rules;
  if Matches = 1 then
    ChangeExistingRule(Rules, Exe, Port)
  else begin
    Rule := NewFirewallRule(Exe, Port);
    Rules.Add(Rule);
    Log('Added firewall rule: ' + Name + ', UDP ' + IntToStr(Port));
  end;
end;
