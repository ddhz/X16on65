----------------------------------------------------------------------------------
-- Commander X16 for MEGA65 -- the MEGA65's keyboard as the X16's PS/2 keyboard
--
-- Based on MiSTer2MEGA65's template (sy2002 and MJoergen, GPL v3).
-- Testbench: sim/tb/tb_keyboard.sv. Everything runs in the core's clock (cpu_clk, 8 MHz).
--
-- 1. Scan. M2M steps key_num_i through 0 .. 79 (1.1 ms); key_pressed_n_i is the debounced state of that key. When a scan
--    is complete, a snapshot is evaluated: one key per clock (walk), then at most one PS/2 event (send). A scan must
--    therefore last at least 85 clocks; M2M's lasts 8960.
-- 2. Meaning. A key is accepted at the second scan that sees it down: Shift and MEGA are read before or after it in one scan. Its PS/2
--    code and modifiers are fixed then and put into a queue of presses, so keys keep their order and their own
--    modifiers even when the SMC's queue is full. More than 8 waiting presses: the new ones are ignored.
-- 3. Modifiers. A waiting press gets its own modifiers. While the last key pressed is a translated one and still held, the modifiers
--    stay as they are, because the bridge repeats that key (and pressing a modifier would make it repeat the modifier instead).
--    Otherwise the X16 sees the real ones. Released before pressed, one per scan: Shift and Alt never overlap by accident.
-- 4. Keys down on the X16 are remembered with their code in 8 slots, so the release always matches the press. A press whose
--    code is already down (`+` and `=` are the same US key) is preceded by a release. No free slot: the press is ignored.
-- 5. Flow control. Nothing is sent while the SMC's queue holds more than C_QUEUE_MAX of its 16 codes. Room is left for the release that the
--    bridge adds to STOP, and for a repeat.
-- 6. NMI and reset requests do not use the queue. One pulse per press.
-- 7. Reset. The event toggle returns to 0, as in the bridge. Keys held after the reset are ignored until released;
--    CAPS LOCK (key 72, a lock state) is not: the ROM starts with it off, so one press is sent if it is on.
-- 8. RESTORE sends no key. Alone it does nothing; with its partners it is the NMI (6), with ALT it is Start (joypad.vhd).
-- 9. ALT (without CTRL and MEGA) is the ROM's AltGr, and Shift and MEGA together are no translation: both send the code of the key alone with the
--    real modifiers. Two exceptions, for the place of ' on a US keyboard: Shift + 7 with MEGA or ALT is Alt + ' (ae, the real Shift hidden), and
--    Shift + : with them is Alt + Shift + ' (AE). Not with CTRL, and not with MEGA and ALT together.
-- 10. The ROM switches the character set when a modifier press makes exactly Shift + Alt. So the Shift that MEGA + Shift + 7 has hidden stays hidden
--    (hide_shift) while both are held, until a later key needs it. That key then switches the set again: accepted.
-- 11. With alt_layer_i, ALT is never sent: while it is down, the keys of layer_key and the modifiers MEGA and CTRL are keys the MEGA65 does not
--    have (keypad, Windows, right Ctrl ...), and every other key is as if ALT were up. With Windows or right Ctrl held: V_PLAIN. CTRL and MEGA
--    keep what they were when pressed (ctrl_ext, mega_ext), and are sent from their second scan on, as ALT may be seen one scan later.
--    The requests (6) are made from the keys themselves, so they do not depend on this.
----------------------------------------------------------------------------------

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

entity keyboard is
   port (
      clk_main_i           : in  std_logic;                       -- core clock
      reset_n_i            : in  std_logic;                       -- the X16's cpu_reset_n, synchronous

      -- Interface to the MEGA65 keyboard
      key_num_i            : in  integer range 0 to 79;           -- cycles through all MEGA65 keys
      key_pressed_n_i      : in  std_logic;                       -- low active: is key_num_i pressed right now?

      alt_layer_i          : in  std_logic;                       -- menu: ALT with another key gives the X16's extra keys

      -- X16
      queue_count_i        : in  std_logic_vector(4 downto 0);    -- key codes in the SMC's queue, 0 to 16
      ps2_key_o            : out std_logic_vector(10 downto 0);   -- toggle, pressed, extended, PS/2 set 2 code
      nmi_req_o            : out std_logic;                       -- one-cycle pulses
      reset_req_o          : out std_logic
   );
end entity keyboard;

architecture beh of keyboard is

   -- MEGA65 key codes that kb_key_num_i is using while
   -- kb_key_pressed_n_i is signalling (low active) which key is pressed
   constant m65_ins_del       : integer := 0;
   constant m65_return        : integer := 1;
   constant m65_horz_crsr     : integer := 2;   -- means cursor right in C64 terminology
   constant m65_f7            : integer := 3;
   constant m65_f1            : integer := 4;
   constant m65_f3            : integer := 5;
   constant m65_f5            : integer := 6;
   constant m65_vert_crsr     : integer := 7;   -- means cursor down in C64 terminology
   constant m65_3             : integer := 8;
   constant m65_w             : integer := 9;
   constant m65_a             : integer := 10;
   constant m65_4             : integer := 11;
   constant m65_z             : integer := 12;
   constant m65_s             : integer := 13;
   constant m65_e             : integer := 14;
   constant m65_left_shift    : integer := 15;
   constant m65_5             : integer := 16;
   constant m65_r             : integer := 17;
   constant m65_d             : integer := 18;
   constant m65_6             : integer := 19;
   constant m65_c             : integer := 20;
   constant m65_f             : integer := 21;
   constant m65_t             : integer := 22;
   constant m65_x             : integer := 23;
   constant m65_7             : integer := 24;
   constant m65_y             : integer := 25;
   constant m65_g             : integer := 26;
   constant m65_8             : integer := 27;
   constant m65_b             : integer := 28;
   constant m65_h             : integer := 29;
   constant m65_u             : integer := 30;
   constant m65_v             : integer := 31;
   constant m65_9             : integer := 32;
   constant m65_i             : integer := 33;
   constant m65_j             : integer := 34;
   constant m65_0             : integer := 35;
   constant m65_m             : integer := 36;
   constant m65_k             : integer := 37;
   constant m65_o             : integer := 38;
   constant m65_n             : integer := 39;
   constant m65_plus          : integer := 40;
   constant m65_p             : integer := 41;
   constant m65_l             : integer := 42;
   constant m65_minus         : integer := 43;
   constant m65_dot           : integer := 44;
   constant m65_colon         : integer := 45;
   constant m65_at            : integer := 46;
   constant m65_comma         : integer := 47;
   constant m65_gbp           : integer := 48;
   constant m65_asterisk      : integer := 49;
   constant m65_semicolon     : integer := 50;
   constant m65_clr_home      : integer := 51;
   constant m65_right_shift   : integer := 52;
   constant m65_equal         : integer := 53;
   constant m65_arrow_up      : integer := 54;  -- symbol, not cursor
   constant m65_slash         : integer := 55;
   constant m65_1             : integer := 56;
   constant m65_arrow_left    : integer := 57;  -- symbol, not cursor
   constant m65_ctrl          : integer := 58;
   constant m65_2             : integer := 59;
   constant m65_space         : integer := 60;
   constant m65_mega          : integer := 61;
   constant m65_q             : integer := 62;
   constant m65_run_stop      : integer := 63;
   constant m65_no_scrl       : integer := 64;
   constant m65_tab           : integer := 65;
   constant m65_alt           : integer := 66;
   constant m65_help          : integer := 67;
   constant m65_f9            : integer := 68;
   constant m65_f11           : integer := 69;
   constant m65_f13           : integer := 70;
   constant m65_esc           : integer := 71;
   constant m65_capslock      : integer := 72;
   constant m65_up_crsr       : integer := 73;  -- cursor up
   constant m65_left_crsr     : integer := 74;  -- cursor left
   constant m65_restore       : integer := 75;

   constant C_QUEUE_MAX       : natural := 12;

   subtype code_t is std_logic_vector(8 downto 0);        -- extended, PS/2 set 2 code

   -- Modifiers, in the order of pressing; released in the opposite order. CTRL is the outermost, so that Shift + MEGA with
   -- CTRL does not pass through "Shift and Alt only", which switches the character set.
   subtype mods_t is std_logic_vector(6 downto 0);
   constant C_CTRL            : natural := 0;
   constant C_RCTRL           : natural := 1;             -- CTRL in the ALT layer
   constant C_MEGA            : natural := 2;             -- left Alt
   constant C_ALT             : natural := 3;             -- right Alt
   constant C_WIN             : natural := 4;             -- left Windows: MEGA in the ALT layer
   constant C_LSHIFT          : natural := 5;
   constant C_RSHIFT          : natural := 6;             -- also the added Shift
   type mod_codes_t is array (0 to 6) of code_t;
   constant C_MOD_CODES       : mod_codes_t := ("000010100", "100010100", "000010001", "100010001", "100011111", "000010010", "001011001");
   constant C_CAPS_CODE       : code_t := "001011000";

   -- What a MEGA65 key gives on the X16
   type meaning_t is record
      valid  : std_logic;
      code   : code_t;
      forced : std_logic;        -- '0': with the real modifiers; '1': with these only:
      shift  : std_logic;
      alt    : std_logic;        -- left Alt
      altgr  : std_logic;        -- right Alt
   end record;
   constant C_NOTHING         : meaning_t := ('0', "000000000", '0', '0', '0', '0');

   function real_mods (code : std_logic_vector(7 downto 0)) return meaning_t is
   begin return ('1', '0' & code, '0', '0', '0', '0'); end function;
   function real_ext  (code : std_logic_vector(7 downto 0)) return meaning_t is      -- extended key
   begin return ('1', '1' & code, '0', '0', '0', '0'); end function;
   function no_mods   (code : std_logic_vector(7 downto 0)) return meaning_t is
   begin return ('1', '0' & code, '1', '0', '0', '0'); end function;
   function with_shift(code : std_logic_vector(7 downto 0)) return meaning_t is
   begin return ('1', '0' & code, '1', '1', '0', '0'); end function;
   function with_alt  (code : std_logic_vector(7 downto 0)) return meaning_t is
   begin return ('1', '0' & code, '1', '0', '1', '0'); end function;
   function with_altgr(code : std_logic_vector(7 downto 0)) return meaning_t is
   begin return ('1', '0' & code, '1', '0', '0', '1'); end function;

   type variant_t is (V_ALONE, V_SHIFT, V_MEGA, V_PLAIN, V_SHIFT_MEGA, V_SHIFT_ALT);

   -- One row of the table: alone, with Shift, with MEGA. V_PLAIN (CTRL, or ALT): no translation, the code of the key
   -- alone with the real modifiers. V_SHIFT_MEGA, V_SHIFT_ALT (exactly these two): the same, but for two keys below.
   function pick (v : variant_t; alone, shifted, mega : meaning_t) return meaning_t is
      variable m : meaning_t;
   begin
      case v is
         when V_ALONE => m := alone;
         when V_SHIFT => m := shifted;
         when V_MEGA  => m := mega;
         when V_PLAIN | V_SHIFT_MEGA | V_SHIFT_ALT =>
            m := alone;
            m.forced := '0';
      end case;
      return m;
   end function;

   -- The key table. `shift` is for the F-keys, whose second legend does not depend on the other modifiers.
   function key_meaning (k : natural; v : variant_t; shift : std_logic) return meaning_t is
   begin
      if v = V_SHIFT_MEGA or v = V_SHIFT_ALT then
         if k = m65_7 and v = V_SHIFT_MEGA then return with_alt  (x"52");   -- ae
         elsif k = m65_7                   then return with_altgr(x"52");
         elsif k = m65_colon               then return real_mods (x"52");   -- AE
         end if;
      end if;

      case k is
         -- letters
         when m65_a => return real_mods(x"1C");   when m65_b => return real_mods(x"32");
         when m65_c => return real_mods(x"21");   when m65_d => return real_mods(x"23");
         when m65_e => return real_mods(x"24");   when m65_f => return real_mods(x"2B");
         when m65_g => return real_mods(x"34");   when m65_h => return real_mods(x"33");
         when m65_i => return real_mods(x"43");   when m65_j => return real_mods(x"3B");
         when m65_k => return real_mods(x"42");   when m65_l => return real_mods(x"4B");
         when m65_m => return real_mods(x"3A");   when m65_n => return real_mods(x"31");
         when m65_o => return real_mods(x"44");   when m65_p => return real_mods(x"4D");
         when m65_q => return real_mods(x"15");   when m65_r => return real_mods(x"2D");
         when m65_s => return real_mods(x"1B");   when m65_t => return real_mods(x"2C");
         when m65_u => return real_mods(x"3C");   when m65_v => return real_mods(x"2A");
         when m65_w => return real_mods(x"1D");   when m65_x => return real_mods(x"22");
         when m65_y => return real_mods(x"35");   when m65_z => return real_mods(x"1A");
         -- digits
         when m65_1 => return real_mods(x"16");
         when m65_2 => return pick(v, real_mods(x"1E"), with_shift(x"52"), real_mods(x"1E"));   -- "
         when m65_3 => return real_mods(x"26");
         when m65_4 => return real_mods(x"25");
         when m65_5 => return real_mods(x"2E");
         when m65_6 => return pick(v, real_mods(x"36"), with_shift(x"3D"), real_mods(x"36"));   -- &
         when m65_7 => return pick(v, real_mods(x"3D"), no_mods   (x"52"), real_mods(x"3D"));   -- '
         when m65_8 => return pick(v, real_mods(x"3E"), with_shift(x"46"), real_mods(x"3E"));   -- (
         when m65_9 => return pick(v, real_mods(x"46"), with_shift(x"45"), real_mods(x"46"));   -- )
         when m65_0 => return pick(v, real_mods(x"45"), C_NOTHING,         real_mods(x"45"));
         -- symbol keys
         when m65_plus       => return pick(v, with_shift(x"55"), with_alt  (x"0E"), with_alt  (x"55"));
         when m65_minus      => return pick(v, no_mods   (x"4E"), with_shift(x"4E"), with_alt  (x"4E"));
         when m65_gbp        => return pick(v, no_mods   (x"5D"), with_shift(x"5D"), with_alt  (x"5D"));
         when m65_at         => return pick(v, with_shift(x"1E"), with_shift(x"54"), with_alt  (x"54"));
         when m65_asterisk   => return pick(v, with_shift(x"3E"), with_shift(x"5B"), with_alt  (x"5B"));
         when m65_arrow_up   => return pick(v, with_shift(x"36"), with_shift(x"0E"), with_shift(x"0E"));
         when m65_arrow_left => return pick(v, no_mods   (x"0E"), no_mods   (x"0E"), with_alt  (x"0E"));   -- MEGA: dead key `
         when m65_colon      => return pick(v, with_shift(x"4C"), no_mods   (x"54"), with_shift(x"54"));
         when m65_semicolon  => return pick(v, no_mods   (x"4C"), no_mods   (x"5B"), with_shift(x"5B"));
         when m65_equal      => return pick(v, no_mods   (x"55"), with_shift(x"4E"), with_shift(x"4E"));
         when m65_comma      => return pick(v, no_mods   (x"41"), with_shift(x"41"), with_shift(x"0E"));
         when m65_dot        => return pick(v, no_mods   (x"49"), with_shift(x"49"), with_shift(x"5D"));
         when m65_slash      => return pick(v, no_mods   (x"4A"), with_shift(x"4A"), no_mods   (x"5D"));
         -- control keys
         when m65_space      => return real_mods(x"29");
         when m65_return     => return real_mods(x"5A");
         when m65_esc        => return real_mods(x"76");
         when m65_tab        => return real_mods(x"0D");
         when m65_no_scrl    => return real_mods(x"7E");
         when m65_run_stop   => return real_ext (x"77");
         when m65_horz_crsr  => return real_ext (x"74");
         when m65_left_crsr  => return real_ext (x"6B");
         when m65_up_crsr    => return pick(v, real_ext(x"75"), real_ext(x"75"), real_ext(x"7D"));    -- Page Up
         when m65_vert_crsr  => return pick(v, real_ext(x"72"), real_ext(x"72"), real_ext(x"7A"));    -- Page Down
         when m65_clr_home   => return pick(v, real_ext(x"6C"), real_ext(x"6C"),
                                            meaning_t'('1', "101101001", '1', '0', '0', '0'));       -- End, no modifier
         -- Forward Delete; never sent while CTRL is down (V_PLAIN), or the SMC would reset
         when m65_ins_del    => return pick(v, real_mods(x"66"), real_mods(x"66"), real_ext(x"71"));
         -- F-keys
         when m65_f1  => if shift = '1' then return real_mods(x"06"); else return real_mods(x"05"); end if;
         when m65_f3  => if shift = '1' then return real_mods(x"0C"); else return real_mods(x"04"); end if;
         when m65_f5  => if shift = '1' then return real_mods(x"0B"); else return real_mods(x"03"); end if;
         when m65_f7  => if shift = '1' then return real_mods(x"0A"); else return real_mods(x"83"); end if;
         when m65_f9  => if shift = '1' then return real_mods(x"09"); else return real_mods(x"01"); end if;
         when m65_f11 => if shift = '1' then return real_mods(x"07"); else return real_mods(x"78"); end if;
         when m65_f13 => return pick(v, real_ext(x"69"), real_ext(x"69"), real_ext(x"2F"));   -- End, Shift + End, Menu
         -- modifiers, CAPS LOCK and RESTORE are handled below; HELP is M2M's
         when others  => return C_NOTHING;
      end case;
   end function;

   -- The keys of the ALT layer (alt_layer_i), with the real modifiers; C_NOTHING: not in it
   function layer_key (k : natural) return meaning_t is
   begin
      case k is
         -- keypad
         when m65_0        => return real_mods(x"70");   when m65_1     => return real_mods(x"69");
         when m65_2        => return real_mods(x"72");   when m65_3     => return real_mods(x"7A");
         when m65_4        => return real_mods(x"6B");   when m65_5     => return real_mods(x"73");
         when m65_6        => return real_mods(x"74");   when m65_7     => return real_mods(x"6C");
         when m65_8        => return real_mods(x"75");   when m65_9     => return real_mods(x"7D");
         when m65_dot      => return real_mods(x"71");   when m65_plus  => return real_mods(x"79");
         when m65_minus    => return real_mods(x"7B");   when m65_asterisk => return real_mods(x"7C");
         when m65_slash    => return real_ext (x"4A");   when m65_return => return real_ext(x"5A");
         -- others
         when m65_ins_del  => return real_ext (x"70");   -- Insert
         when m65_f13      => return real_ext (x"7C");   -- Print Screen
         when m65_no_scrl  => return real_mods(x"77");   -- Num Lock
         when others       => return C_NOTHING;
      end case;
   end function;

   -- scan
   signal image         : std_logic_vector(79 downto 0) := (others => '1');   -- as it comes in, active low
   signal key_num_d     : integer range 0 to 79 := 0;
   signal settle        : natural range 0 to 2 := 2;                          -- scans to wait after a reset
   signal blocked       : std_logic_vector(79 downto 0) := (others => '0');   -- held since the reset
   signal scan          : std_logic_vector(79 downto 0) := (others => '0');   -- last complete scan, '1' = down
   signal prev          : std_logic_vector(79 downto 0) := (others => '0');   -- the scan before
   signal held          : std_logic_vector(79 downto 0) := (others => '0');   -- down and accepted
   signal caps_lock     : std_logic := '0';
   signal ctrl_ext      : std_logic := '0';                                   -- CTRL, MEGA: pressed in the ALT layer
   signal mega_ext      : std_logic := '0';
   signal nmi_was       : std_logic := '0';
   signal reset_was     : std_logic := '0';

   type state_t is (S_IDLE, S_WALK, S_SEND);
   signal state         : state_t := S_IDLE;
   signal walk          : integer range 0 to 79 := 0;

   -- presses waiting to be sent
   type press_t is record
      key    : integer range 0 to 79;
      code   : code_t;
      forced : std_logic;
      mods   : mods_t;
   end record;
   type presses_t is array (0 to 7) of press_t;
   signal presses       : presses_t := (others => (0, (others => '0'), '0', (others => '0')));
   signal press_rd      : unsigned(2 downto 0) := (others => '0');
   signal press_wr      : unsigned(2 downto 0) := (others => '0');
   signal press_count   : natural range 0 to 8 := 0;

   -- what the X16 has been told
   type slot_t is record
      used   : std_logic;
      key    : integer range 0 to 79;
      code   : code_t;
   end record;
   type slots_t is array (0 to 7) of slot_t;
   signal slots         : slots_t := (others => ('0', 0, (others => '0')));
   signal mods_sent     : mods_t := (others => '0');
   signal caps_sent     : std_logic := '0';                                   -- lock state the ROM knows
   signal caps_down     : std_logic := '0';                                   -- its key is down
   signal frozen        : std_logic := '0';                                   -- last key pressed is translated and held
   signal frozen_slot   : integer range 0 to 7 := 0;
   signal hide_shift    : std_logic := '0';                                   -- the real Shift is not sent: point 10 of the header
   signal ps2_event     : std_logic_vector(10 downto 0) := (others => '0');

begin

   ps2_key_o <= ps2_event;

   main : process (clk_main_i)
      variable down      : std_logic_vector(79 downto 0);
      variable now       : std_logic;
      variable shift     : std_logic;
      variable layer     : std_logic;                             -- ALT is down and is the layer
      variable ctrl_x    : std_logic;
      variable mega_x    : std_logic;
      variable real      : mods_t;
      variable v         : variant_t;
      variable m         : meaning_t;
      variable p         : press_t;
      variable waiting   : boolean;
      variable target    : mods_t;
      variable sent      : boolean;

      procedure send (pressed : std_logic; code : code_t) is
      begin
         ps2_event <= (not ps2_event(10)) & pressed & code;
         sent  := true;
      end procedure;
   begin
      if rising_edge(clk_main_i) then
         image(key_num_i) <= key_pressed_n_i;
         key_num_d        <= key_num_i;
         nmi_req_o        <= '0';
         reset_req_o      <= '0';

         -- the real modifiers
         real           := (others => '0');
         layer          := alt_layer_i and scan(m65_alt);
         ctrl_x         := (held(m65_ctrl) and ctrl_ext) or (not held(m65_ctrl) and layer);
         mega_x         := (held(m65_mega) and mega_ext) or (not held(m65_mega) and layer);
         real(C_CTRL)   := scan(m65_ctrl) and not ctrl_x;
         real(C_RCTRL)  := scan(m65_ctrl) and ctrl_x;
         real(C_MEGA)   := scan(m65_mega) and not mega_x;
         real(C_WIN)    := scan(m65_mega) and mega_x;
         real(C_ALT)    := scan(m65_alt) and not alt_layer_i;
         real(C_LSHIFT) := scan(m65_left_shift);
         real(C_RSHIFT) := scan(m65_right_shift);
         shift          := real(C_LSHIFT) or real(C_RSHIFT);

         case state is

            when S_IDLE =>
               -- key 79 was written at the edge before this one: `image` holds a complete scan
               if key_num_d = 79 and key_num_i = 0 then
                  down := not image;
                  if settle /= 0 then
                     settle  <= settle - 1;
                     blocked <= down;
                  else
                     blocked   <= blocked and down;
                     caps_lock <= down(m65_capslock);
                     down      := down and not blocked;
                     scan      <= down;

                     now := down(m65_restore) and (down(m65_run_stop) or (down(m65_ctrl) and down(m65_mega)));
                     nmi_req_o <= now and not nmi_was;
                     nmi_was   <= now;
                     now := down(m65_ctrl) and down(m65_mega) and down(m65_ins_del);
                     reset_req_o <= now and not reset_was;
                     reset_was   <= now;

                     walk  <= 0;
                     state <= S_WALK;
                  end if;
               end if;

            -- accept keys at their second scan, one key per clock
            when S_WALK =>
               prev(walk) <= scan(walk);
               if scan(walk) = '0' then
                  held(walk) <= '0';
               elsif prev(walk) = '1' and held(walk) = '0' then
                  held(walk) <= '1';
                  if walk = m65_ctrl then ctrl_ext <= layer; end if;
                  if walk = m65_mega then mega_ext <= layer; end if;
                  if (real(C_CTRL) or real(C_RCTRL) or real(C_WIN)) = '1' then v := V_PLAIN;
                  elsif shift = '1' and real(C_MEGA) = '1' then
                     if real(C_ALT) = '1'                            then v := V_PLAIN; else v := V_SHIFT_MEGA; end if;
                  elsif real(C_MEGA) = '1'                           then v := V_MEGA;
                  elsif real(C_ALT) = '1' then
                     if shift = '1'                                  then v := V_SHIFT_ALT; else v := V_PLAIN; end if;
                  elsif shift = '1'                                  then v := V_SHIFT;
                  else                                                    v := V_ALONE;
                  end if;
                  m := key_meaning(walk, v, shift);
                  if layer = '1' and layer_key(walk).valid = '1' then
                     m := layer_key(walk);
                  end if;
                  p := (walk, m.code, m.forced, real);
                  if m.forced = '1' then
                     p.mods         := (others => '0');
                     p.mods(C_MEGA) := m.alt;
                     p.mods(C_ALT)  := m.altgr;
                     if m.shift = '1' then
                        p.mods(C_LSHIFT) := real(C_LSHIFT);
                        p.mods(C_RSHIFT) := real(C_RSHIFT) or not real(C_LSHIFT);
                     end if;
                  end if;
                  if m.valid = '1' and press_count /= 8 then
                     presses(to_integer(press_wr)) <= p;
                     press_wr    <= press_wr + 1;
                     press_count <= press_count + 1;
                  end if;
               end if;
               if walk = 79 then
                  state <= S_SEND;
               else
                  walk <= walk + 1;
               end if;

            -- at most one event
            when S_SEND =>
               state   <= S_IDLE;
               sent    := false;
               p       := presses(to_integer(press_rd));
               waiting := press_count /= 0;

               if shift = '0' or real(C_MEGA) = '0' then
                  hide_shift <= '0';
               end if;

               if unsigned(queue_count_i) <= C_QUEUE_MAX then
                  -- 1. release keys
                  if caps_down = '1' then
                     send('0', C_CAPS_CODE);
                     caps_down <= '0';
                  end if;
                  for i in slots'range loop
                     if not sent and slots(i).used = '1' and
                        (held(slots(i).key) = '0' or (waiting and (slots(i).key = p.key or slots(i).code = p.code))) then
                        send('0', slots(i).code);
                        slots(i).used <= '0';
                        if frozen_slot = i then
                           frozen <= '0';
                        end if;
                     end if;
                  end loop;

                  -- 2. release modifiers, 3. press modifiers
                  if waiting then
                     target := p.mods;
                  elsif frozen = '1' then
                     target := mods_sent;
                  else
                     target := real;
                     if alt_layer_i = '1' then                     -- not before it is known what they are
                        target(C_CTRL)  := real(C_CTRL)  and held(m65_ctrl);
                        target(C_RCTRL) := real(C_RCTRL) and held(m65_ctrl);
                        target(C_MEGA)  := real(C_MEGA)  and held(m65_mega);
                        target(C_WIN)   := real(C_WIN)   and held(m65_mega);
                     end if;
                     if hide_shift = '1' then
                        target(C_LSHIFT) := '0';
                        target(C_RSHIFT) := '0';
                     end if;
                  end if;
                  for i in mods_t'high downto 0 loop
                     if not sent and mods_sent(i) = '1' and target(i) = '0' then
                        send('0', C_MOD_CODES(i));
                        mods_sent(i) <= '0';
                     end if;
                  end loop;
                  for i in 0 to mods_t'high loop
                     if not sent and mods_sent(i) = '0' and target(i) = '1' then
                        send('1', C_MOD_CODES(i));
                        mods_sent(i) <= '1';
                     end if;
                  end loop;

                  -- 4. press a key
                  if not sent and caps_lock /= caps_sent then
                     send('1', C_CAPS_CODE);
                     caps_sent <= caps_lock;
                     caps_down <= '1';
                  end if;
                  if not sent and waiting then
                     for i in slots'range loop
                        if not sent and slots(i).used = '0' then
                           send('1', p.code);
                           slots(i)    <= ('1', p.key, p.code);
                           frozen      <= p.forced;
                           frozen_slot <= i;
                           -- only MEGA + Shift + 7 is a 7 with an added Alt; any other press brings the Shift it needs
                           hide_shift  <= '0';
                           if p.key = m65_7 and p.forced = '1' and p.mods(C_MEGA) = '1' and shift = '1' and real(C_MEGA) = '1' then
                              hide_shift <= '1';
                           end if;
                        end if;
                     end loop;
                     press_rd    <= press_rd + 1;
                     press_count <= press_count - 1;
                  end if;
               end if;
         end case;

         if reset_n_i = '0' then
            settle      <= 2;
            blocked     <= (others => '0');
            scan        <= (others => '0');
            prev        <= (others => '0');
            held        <= (others => '0');
            caps_lock   <= '0';
            nmi_was     <= '0';
            reset_was   <= '0';
            nmi_req_o   <= '0';
            reset_req_o <= '0';
            state       <= S_IDLE;
            press_rd    <= (others => '0');
            press_wr    <= (others => '0');
            press_count <= 0;
            for i in slots'range loop
               slots(i).used <= '0';
            end loop;
            mods_sent   <= (others => '0');
            caps_sent   <= '0';
            caps_down   <= '0';
            frozen      <= '0';
            hide_shift  <= '0';
            ps2_event   <= (others => '0');
         end if;
      end if;
   end process main;

end architecture beh;
