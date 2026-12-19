init()
{
    setdvarifuninitialized( "addbot", 0 );
    setdvarifuninitialized( "removebot", 0 );
    setdvarifuninitialized( "removeallbots", 0 );
    setdvarifuninitialized( "botdifficulty", 0 );
    setdvarifuninitialized( "botteam", 0 );
    setdvarifuninitialized( "applybotdifficulty", 0 );
    setdvarifuninitialized( "botpreset", 0 );
    setdvarifuninitialized( "botresetmodifiers", 0 );
    setdvarifuninitialized( "botautospawn", 0 );
    setdvarifuninitialized( "botautofill", 0 );
    setdvarifuninitialized( "botautofill_target", 0 );
    setdvarifuninitialized( "botmaxwz", 12 );

    setdvarifuninitialized( "botmod_apply", 0 );
    setdvarifuninitialized( "botmod_ai", 0 );
    setdvarifuninitialized( "botmod_noattack", 0 );
    setdvarifuninitialized( "botmod_nomove", 0 );
    setdvarifuninitialized( "botmod_nogrenade", 0 );
    setdvarifuninitialized( "botmod_nostreaks", 0 );
    setdvarifuninitialized( "botmod_notarget", 0 );
    setdvarifuninitialized( "botmod_god", 0 );
    setdvarifuninitialized( "botmod_skipcam", 0 );

    setdvarifuninitialized( "bots_stat_total", 0 );
    setdvarifuninitialized( "bots_stat_alive", 0 );
    setdvarifuninitialized( "bots_stat_enemies", 0 );
    setdvarifuninitialized( "bots_stat_allies", 0 );
    setdvarifuninitialized( "bots_stat_max", 12 );
    setdvarifuninitialized( "bots_stat_pending", 0 );
    setdvarifuninitialized( "bots_stat_is_wz", 0 );

    level.bots_pending = 0;
    level.bots_in_flight = 0;
    level.bot_spawn_queue = [];
    level.bot_spawn_running = 0;
    level.wz_host_ground_since = 0;
    level.wz_last_ground_origin = undefined;

    apply_warzone_stability_guards();

    level thread monitor_bot_commands();
    level thread monitor_bot_stats();
    level thread monitor_bot_autospawn();
    level thread monitor_bot_autofill();
    if ( is_warzone_gametype() )
        level thread monitor_warzone_bots();
}

set_engine_dvar( obf_name, plain_name, val )
{
    if ( isdefined( obf_name ) && obf_name != "" )
        setdvar( obf_name, val );
    if ( isdefined( plain_name ) && plain_name != "" )
        setdvar( plain_name, val );
}

apply_warzone_stability_guards()
{
    is_wz = is_warzone_gametype();
    if ( is_wz )
        setdvar( "bots_stat_is_wz", 1 );
    else
        setdvar( "bots_stat_is_wz", 0 );

    // Listen-server bot performance guards: bots are local AI and never consume
    // network snapshots; skipping bot snapshot serialization and loopback zlib
    // keeps SV_Frame (20 Hz) under 50 ms so controls stay responsive without
    // packet burst. Set both IW8 1.44 obfuscated names and plaintext names.
    set_engine_dvar( "QRLOOQKLR", "sv_sendSnapshotsToBots", 0 );
    set_engine_dvar( "OLMRMNQOKS", "sv_useExtraCompress", 0 );
    set_engine_dvar( "LMSOTPTQR", "sv_snapshotWorkersDeferMessageBuild", 1 );
    set_engine_dvar( "MQRSRKTPQR", "sv_botsSimulatedLatency", 0 );
    set_engine_dvar( "OLMKKTSOQN", "sv_botsSimulatedJitter", 0 );

    // Reclaim Havok physics memory headroom from non-visual cloth, glass, and
    // corpse/ragdoll allocations so mp_don4_cg_* collision tiles stay stable.
    set_engine_dvar( "LPLMNTRPQR", "physics_enableCharacterSoftBody", 0 );
    set_engine_dvar( "LLTTMRLPOL", "physics_processWorkerCommandsWhenWaiting_enabled", 1 );
    set_engine_dvar( "LLTLMSKMQ", "glass_physics_chance", 0 );
    set_engine_dvar( "LOOKTNMOSQ", "particle_enable_physics_light", 0 );
    set_engine_dvar( "LKLQPTQLQL", "ragdoll_max_simulating", 4 );
    set_engine_dvar( "OMTOTLTNRP", "ai_corpseLimit", 4 );

    // Disable on-demand HTTP texture streaming and DLog/telemetry across both
    // MP and Warzone so offline/modded sessions never hit CDN fetches or DLog
    // serialization crashes. Set both IW8 1.44 obfuscated and plain names.
    set_engine_dvar( "LTNRTMMPKQ", "stream_http", 0 );
    set_engine_dvar( "OPPPMPTPL", "stream_httpDownloadEnabled", 0 );
    set_engine_dvar( "PRQSKSQT", "stream_dlog_analytics_enabled", 0 );
    set_engine_dvar( "NKLQKPPOMR", "dlog_enabled", 0 );
    set_engine_dvar( "NQLOTSRTQR", "dlog_env", -1 );
    set_engine_dvar( "OLMOMNKNNN", "telemetry_active", 0 );
    set_engine_dvar( "NPNRORTPOS", "telemetry_directActive", 0 );

    if ( !is_wz )
        return;

    // Allow brief Mem_Paged VirtualAlloc retries and bound simultaneous
    // Warzone bot model/weapon transients to prevent fixed virtual pool
    // fragmentation without lowering texture quality.
    set_engine_dvar( "NLSRMTOQRT", "mem_paged_virtualAlloc_retryCount", 12 );
    set_engine_dvar( "LMTOPKNMSN", "mem_paged_virtualAlloc_retrySleep", 25 );
    set_engine_dvar( "OQTSTMNOT", "com_maxStreamedBodiesMp", 8 );
    set_engine_dvar( "NKMOLTTSST", "com_maxStreamedBodiesForLargePlayerCounts", 6 );
    set_engine_dvar( "RSQOSOKOK", "com_maxStreamedHeadsMp", 8 );
    set_engine_dvar( "MSTKPKSRQO", "com_maxStreamedHeadsForLargePlayerCounts", 6 );
    set_engine_dvar( "LSPTSKORSQ", "com_maxStreamedWeaponsMp", 16 );
}

apply_bot_modifiers_from_bridge()
{
    set_engine_dvar( "NKOLRNSOKM", "bot_DisableAllAI", getdvarint( "botmod_ai", 0 ) );
    set_engine_dvar( "NSRQOLSQLT", "bot_DisableAttack", getdvarint( "botmod_noattack", 0 ) );
    set_engine_dvar( "MORQPNORMS", "bot_DisableMovement", getdvarint( "botmod_nomove", 0 ) );
    set_engine_dvar( "LRONSQQOOR", "bot_DisableGrenadeThrow", getdvarint( "botmod_nogrenade", 0 ) );
    set_engine_dvar( "SRNSRQLQ", "bot_DisableKillstreaks", getdvarint( "botmod_nostreaks", 0 ) );
    set_engine_dvar( "MKQNRNNKQN", "bot_NoTarget", getdvarint( "botmod_notarget", 0 ) );
    set_engine_dvar( "NNNMPLPMSK", "bot_GodMode", getdvarint( "botmod_god", 0 ) );
    set_engine_dvar( "NKKQNKLROO", "bot_SkipKillcams", getdvarint( "botmod_skipcam", 0 ) );
}

monitor_bot_commands()
{
    level endon( "game_ended" );

    for ( ;; )
    {
        wait 0.25;

        if ( getdvarint( "botmod_apply", 0 ) > 0 )
        {
            setdvar( "botmod_apply", 0 );
            apply_bot_modifiers_from_bridge();
        }

        if ( getdvarint( "botresetmodifiers", 0 ) > 0 )
        {
            setdvar( "botresetmodifiers", 0 );
            reset_bot_modifiers();
            iprintlnbold( "^2Bot modifiers reset" );
        }

        preset = getdvarint( "botpreset", 0 );
        if ( preset > 0 )
        {
            setdvar( "botpreset", 0 );
            apply_bot_preset( preset );
            continue;
        }

        if ( getdvarint( "removeallbots", 0 ) > 0 )
        {
            setdvar( "removeallbots", 0 );
            setdvar( "botautofill", 0 );
            cancel_pending_spawns();
            removed = remove_bots_filtered( 999, 0 );
            announce_removed( removed );
            continue;
        }

        rem_count = getdvarint( "removebot", 0 );
        if ( rem_count > 0 )
        {
            setdvar( "removebot", 0 );
            team_mode = getdvarint( "botteam", 0 );
            removed = remove_bots_filtered( rem_count, team_mode );
            if ( getdvarint( "botautofill", 0 ) > 0 )
            {
                target = getdvarint( "botautofill_target", 0 ) - removed;
                if ( target < 0 )
                    target = 0;
                setdvar( "botautofill_target", target );
            }
            announce_removed( removed );
            continue;
        }

        add_count = getdvarint( "addbot", 0 );
        if ( add_count > 0 )
        {
            setdvar( "addbot", 0 );
            diff_idx = getdvarint( "botdifficulty", 0 );
            team_mode = getdvarint( "botteam", 0 );
            spawned = spawn_bot_batch( add_count, diff_idx, team_mode, 1 );
            if ( spawned > 0 )
            {
                cur_bots = count_active_bots();
                setdvar( "botautofill_target", cur_bots + spawned );
            }
            continue;
        }

        if ( getdvarint( "applybotdifficulty", 0 ) > 0 )
        {
            setdvar( "applybotdifficulty", 0 );
            diff_idx = getdvarint( "botdifficulty", 0 );
            updated = apply_difficulty_to_active_bots( diff_idx );
            diff_label = get_difficulty_name( diff_idx );
            diff_color = get_difficulty_color( diff_idx );
            noun = "bots";
            if ( updated == 1 )
                noun = "bot";
            iprintlnbold( "^'updated ^*" + updated + " ^'" + noun + " to " + diff_color + diff_label );
        }
    }
}

monitor_bot_stats()
{
    level endon( "game_ended" );

    prev_total = -1;
    prev_alive = -1;
    prev_enemies = -1;
    prev_allies = -1;
    prev_max = -1;

    for ( ;; )
    {
        total = 0;
        alive = 0;
        enemies = 0;
        allies = 0;
        host_team = get_host_team();

        if ( isdefined( level.players ) )
        {
            foreach ( p in level.players )
            {
                if ( !isdefined( p ) || !isbot( p ) )
                    continue;
                if ( !isdefined( p.connected ) || !p.connected )
                    continue;

                total++;
                if ( isalive( p ) )
                    alive++;

                if ( isdefined( host_team ) && isdefined( p.team ) && p.team == host_team )
                    allies++;
                else
                    enemies++;
            }
        }

        max_cap = get_effective_bot_cap( is_warzone_gametype() );

        if ( total != prev_total )
        {
            setdvar( "bots_stat_total", total );
            prev_total = total;
        }
        if ( alive != prev_alive )
        {
            setdvar( "bots_stat_alive", alive );
            prev_alive = alive;
        }
        if ( enemies != prev_enemies )
        {
            setdvar( "bots_stat_enemies", enemies );
            prev_enemies = enemies;
        }
        if ( allies != prev_allies )
        {
            setdvar( "bots_stat_allies", allies );
            prev_allies = allies;
        }
        if ( max_cap != prev_max )
        {
            setdvar( "bots_stat_max", max_cap );
            prev_max = max_cap;
        }

        wait 0.5;
    }
}

monitor_bot_autospawn()
{
    level endon( "game_ended" );

    waited = 0;
    while ( waited < 60 )
    {
        if ( isdefined( get_host_player() ) )
            break;
        wait 1;
        waited++;
    }

    wait 4;

    auto_count = getdvarint( "botautospawn", 0 );
    if ( auto_count <= 0 )
        return;

    if ( count_all_bot_entities() > 0 )
        return;

    diff_idx = getdvarint( "botdifficulty", 0 );
    team_mode = getdvarint( "botteam", 0 );
    setdvar( "botautofill_target", auto_count );
    spawn_bot_batch( auto_count, diff_idx, team_mode, 1 );
}

monitor_bot_autofill()
{
    level endon( "game_ended" );

    wait 10;

    for ( ;; )
    {
        wait 5;

        if ( getdvarint( "botautofill", 0 ) <= 0 )
            continue;

        is_wz = is_warzone_gametype();
        cap = get_effective_bot_cap( is_wz );

        target = getdvarint( "botautofill_target", 0 );
        if ( target <= 0 )
            target = getdvarint( "botautospawn", 0 );
        cur = count_all_bot_entities() + get_pending_bots();
        if ( target <= 0 && cur > 0 )
        {
            target = cur;
            setdvar( "botautofill_target", target );
        }
        if ( target > cap )
            target = cap;
        if ( target <= 0 )
            continue;

        if ( cur < target )
        {
            diff_idx = getdvarint( "botdifficulty", 0 );
            team_mode = getdvarint( "botteam", 0 );
            spawn_bot_batch( target - cur, diff_idx, team_mode, 0 );
        }
    }
}

is_entity_in_gulag( p )
{
    if ( !isdefined( p ) )
        return 0;
    if ( isdefined( p.gulag ) && p.gulag )
        return 1;
    if ( isdefined( p.in_gulag ) && p.in_gulag )
        return 1;
    if ( isdefined( p.origin ) && p.origin[2] < -4000 )
        return 1;
    return 0;
}

get_difficulty_awareness( idx )
{
    switch ( idx )
    {
        case 0:
            return 0.55;
        case 1:
            return 0.90;
        case 2:
            return 1.25;
        case 3:
            return 1.65;
        default:
            return 0.90;
    }
}

resolve_bot_diff_idx( bot )
{
    if ( isdefined( bot.sil_diff_idx ) )
        return bot.sil_diff_idx;

    d = getdvarint( "botdifficulty", 0 );
    if ( d == 4 )
        d = randomint( 4 );
    if ( d < 0 || d > 3 )
        d = 0;
    bot.sil_diff_idx = d;
    return d;
}

configure_bot_combat_profile( bot, idx )
{
    if ( !isdefined( bot ) || !isbot( bot ) )
        return;

    if ( idx < 0 || idx > 3 )
        idx = 0;

    bot.sil_diff_idx = idx;
    bot botsetdifficulty( get_difficulty_api_name( idx ) );
    bot botsetawareness( get_difficulty_awareness( idx ) );
}

pick_wz_weapon_name( diff_idx )
{
    pool = [];
    if ( diff_idx <= 0 )
    {
        pool[0] = "iw8_pi_golf21";
        pool[1] = "iw8_pi_mike1911";
        pool[2] = "iw8_sm_mpapa5";
    }
    else if ( diff_idx == 1 )
    {
        pool[0] = "iw8_sm_mpapa5";
        pool[1] = "iw8_sm_mpapa7";
        pool[2] = "iw8_ar_kilo433";
    }
    else if ( diff_idx == 2 )
    {
        pool[0] = "iw8_ar_mike4";
        pool[1] = "iw8_ar_kilo433";
        pool[2] = "iw8_sm_mpapa5";
        pool[3] = "iw8_ar_akilo47";
    }
    else
    {
        pool[0] = "iw8_ar_mike4";
        pool[1] = "iw8_ar_akilo47";
        pool[2] = "iw8_sm_mpapa7";
        pool[3] = "iw8_ar_scharlie";
    }
    return pool[ randomint( pool.size ) ];
}

is_real_firearm( wep )
{
    if ( !isdefined( wep ) || isnullweapon( wep ) )
        return 0;
    bname = getweaponbasename( wep );
    if ( !isdefined( bname ) || bname == "" || bname == "none" || bname == "iw8_fists" )
        return 0;
    return 1;
}

// Warzone BR bots that skip the normal drop/loot sequence can end up holding
// iw8_fists (empty hands), causing them to stand passively instead of shooting.
// Ensure every grounded Warzone bot holds a real loaded weapon matching difficulty.
ensure_wz_bot_armed( bot, diff_idx, host )
{
    if ( !isdefined( bot ) || !isalive( bot ) )
        return;

    cur = bot getcurrentweapon();
    if ( is_real_firearm( cur ) )
        return;

    primaries = bot getweaponslistprimaries();
    if ( isdefined( primaries ) )
    {
        foreach ( pw in primaries )
        {
            if ( is_real_firearm( pw ) )
            {
                bot givemaxammo( pw );
                bot switchtoweaponimmediate( pw );
                return;
            }
        }
    }

    wname = pick_wz_weapon_name( diff_idx );
    wep = makeweapon( wname );
    if ( !is_real_firearm( wep ) )
        wep = makeweapon( wname + "_mp" );
    if ( !is_real_firearm( wep ) )
        wep = makeweapon( "iw8_pi_mike1911" );
    if ( !is_real_firearm( wep ) && isdefined( host ) )
    {
        hw = host getcurrentweapon();
        if ( is_real_firearm( hw ) )
            wep = hw;
    }

    if ( is_real_firearm( wep ) )
    {
        bot giveweapon( wep );
        bot givemaxammo( wep );
        bot switchtoweaponimmediate( wep );
    }
}

find_wz_navmesh_point_near( anchor, min_dist, max_dist )
{
    min_ok = min_dist * 0.70;
    max_ok = max_dist * 1.35;

    for ( attempt = 0; attempt < 6; attempt++ )
    {
        ang = randomfloat( 360 );
        dist = randomfloatrange( min_dist, max_dist );
        cand = ( anchor[0] + cos( ang ) * dist, anchor[1] + sin( ang ) * dist, anchor[2] + 64 );
        nav = getclosestpointonnavmesh( cand );
        if ( !isdefined( nav ) )
            continue;
        if ( !ispointonnavmesh( nav ) )
            continue;
        d = distance2d( nav, anchor );
        if ( d < min_ok || d > max_ok )
            continue;
        if ( abs( nav[2] - anchor[2] ) > 1400 )
            continue;
        return nav;
    }

    return undefined;
}

// Keep Warzone bots inside the player's loaded CLOSEST collision streaming
// radius (~132 m) once the host has landed, arm any unarmed bots, recover stuck
// bots, and drive active difficulty-scaled combat pursuit/engagement.
// Processes strictly one bot per 0.35 s tick so SV_Frame stays unaffected.
monitor_warzone_bots()
{
    level endon( "game_ended" );

    host_ground_since = 0;
    last_ground_origin = undefined;
    rr_idx = 0;

    for ( ;; )
    {
        wait 0.35;

        host = get_host_player();
        if ( is_br_airborne_or_infil( host ) )
        {
            host_ground_since = 0;
            level.wz_host_ground_since = 0;
            level.wz_last_ground_origin = undefined;
            continue;
        }

        now = gettime();
        if ( host isonground() )
        {
            if ( host_ground_since == 0 )
                host_ground_since = now;
            level.wz_host_ground_since = host_ground_since;
            last_ground_origin = host.origin;
            level.wz_last_ground_origin = host.origin;
        }

        if ( host_ground_since == 0 || !isdefined( last_ground_origin ) )
            continue;
        if ( ( now - host_ground_since ) < 2000 )
            continue;

        mod_ai = getdvarint( "botmod_ai", 0 ) > 0;
        mod_nomove = getdvarint( "botmod_nomove", 0 ) > 0;
        mod_noattack = getdvarint( "botmod_noattack", 0 ) > 0;
        mod_notarget = getdvarint( "botmod_notarget", 0 ) > 0;
        if ( mod_ai )
            continue;

        if ( !isdefined( level.players ) )
            continue;

        active_bots = [];
        foreach ( p in level.players )
        {
            if ( !isdefined( p ) || !isbot( p ) )
                continue;
            if ( !isdefined( p.connected ) || !p.connected )
                continue;
            if ( !isalive( p ) )
                continue;
            if ( isdefined( p.sessionstate ) && p.sessionstate != "playing" )
                continue;
            if ( is_entity_in_gulag( p ) || !isdefined( p.origin ) )
                continue;
            active_bots[ active_bots.size ] = p;
        }

        if ( active_bots.size <= 0 )
            continue;

        if ( rr_idx >= active_bots.size )
            rr_idx = 0;
        bot = active_bots[ rr_idx ];
        rr_idx++;

        diff_idx = resolve_bot_diff_idx( bot );
        if ( !isdefined( bot.sil_profile_applied ) )
        {
            configure_bot_combat_profile( bot, diff_idx );
            bot.sil_profile_applied = 1;
        }

        anchor = last_ground_origin;
        d2d = distance2d( bot.origin, anchor );
        dz = bot.origin[2] - anchor[2];

        // Relocate bots that strayed outside loaded CLOSEST collision (>132 m),
        // remained stuck high in the sky/heli after landing, or fell under terrain.
        if ( !mod_nomove && ( d2d > 5200 || dz > 4500 || dz < -2200 ) )
        {
            if ( !isdefined( bot.sil_last_reloc ) || ( now - bot.sil_last_reloc ) >= 10000 )
            {
                pos = find_wz_navmesh_point_near( anchor, 1400, 3400 );
                if ( isdefined( pos ) )
                {
                    if ( dz > 3000 )
                        bot unlink();
                    bot setorigin( pos + ( 0, 0, 12 ) );
                    bot botclearscriptgoal();
                    bot.sil_has_goal = 0;
                    bot.sil_stuck_checks = 0;
                    bot.sil_prev_pos = pos;
                    bot.sil_last_reloc = now;
                    bot.sil_next_goal_time = now + 800;
                    ensure_wz_bot_armed( bot, diff_idx, host );
                }
            }
            continue;
        }

        if ( bot isskydiving() || bot isparachuting() )
            continue;

        // Always make sure grounded Warzone bots hold a real firearm instead of fists.
        ensure_wz_bot_armed( bot, diff_idx, host );

        // Difficulty-scaled combat engagement and movement tuning.
        is_enemy = !isdefined( host.team ) || !isdefined( bot.team ) || bot.team != host.team;
        if ( mod_notarget || mod_noattack || !is_enemy )
        {
            bot botclearscriptenemy();
        }
        else
        {
            engage_dist = 1400;
            if ( diff_idx == 1 )
                engage_dist = 2000;
            else if ( diff_idx == 2 )
                engage_dist = 2800;
            else if ( diff_idx >= 3 )
                engage_dist = 3600;

            if ( d2d <= engage_dist )
            {
                if ( diff_idx >= 2 )
                {
                    bot botsetscriptenemy( host );
                }
                else if ( diff_idx == 1 && distance2d( bot.origin, host.origin ) <= 3600 && abs( bot.origin[2] - host.origin[2] ) <= 1000 && sighttracepassed( bot.origin + ( 0, 0, 56 ), host.origin + ( 0, 0, 56 ), 0, bot ) )
                {
                    bot botsetscriptenemy( host );
                }
            }
            else
            {
                bot botclearscriptenemy();
            }
        }

        if ( mod_nomove )
            continue;

        // Detect stuck bots (e.g. trapped on an isolated rooftop/prop) and unstick them.
        if ( !isdefined( bot.sil_prev_pos ) )
        {
            bot.sil_prev_pos = bot.origin;
            bot.sil_stuck_checks = 0;
        }
        else if ( d2d > 450 && distance2d( bot.origin, bot.sil_prev_pos ) < 85 )
        {
            bot.sil_stuck_checks++;
            if ( bot.sil_stuck_checks >= 5 && ( !isdefined( bot.sil_last_reloc ) || ( now - bot.sil_last_reloc ) >= 12000 ) )
            {
                pos = find_wz_navmesh_point_near( anchor, 1400, 3400 );
                if ( isdefined( pos ) )
                {
                    bot setorigin( pos + ( 0, 0, 12 ) );
                    bot botclearscriptgoal();
                    bot.sil_has_goal = 0;
                    bot.sil_stuck_checks = 0;
                    bot.sil_prev_pos = pos;
                    bot.sil_last_reloc = now;
                    bot.sil_next_goal_time = now + 500;
                    continue;
                }
            }
            else if ( bot.sil_stuck_checks == 3 )
            {
                bot botclearscriptgoal();
                bot.sil_has_goal = 0;
                bot.sil_next_goal_time = 0;
            }
        }
        else
        {
            bot.sil_prev_pos = bot.origin;
            bot.sil_stuck_checks = 0;
        }

        // Difficulty-scaled hunt/flank movement:
        // Recruit patrols casually; Regular advances steadily; Hardened flanks;
        // Veteran sprints aggressively and presses close-range gunfights.
        close_release = 900;
        min_goal = 1500;
        max_goal = 3400;
        goal_radius = 350;
        refresh_ms = 10000;
        if ( diff_idx == 1 )
        {
            close_release = 850;
            min_goal = 1000;
            max_goal = 2500;
            goal_radius = 280;
            refresh_ms = 6500;
        }
        else if ( diff_idx == 2 )
        {
            close_release = 750;
            min_goal = 650;
            max_goal = 1800;
            goal_radius = 220;
            refresh_ms = 4500;
        }
        else if ( diff_idx >= 3 )
        {
            close_release = 600;
            min_goal = 400;
            max_goal = 1300;
            goal_radius = 180;
            refresh_ms = 3200;
        }

        if ( d2d <= close_release )
        {
            if ( isdefined( bot.sil_has_goal ) && bot.sil_has_goal )
            {
                bot botclearscriptgoal();
                bot.sil_has_goal = 0;
            }
        }
        else if ( !isdefined( bot.sil_next_goal_time ) || now >= bot.sil_next_goal_time )
        {
            goal = find_wz_navmesh_point_near( anchor, min_goal, max_goal );
            if ( isdefined( goal ) )
            {
                bot botsetscriptgoal( goal, goal_radius, "hunt" );
                bot.sil_has_goal = 1;
            }
            bot.sil_next_goal_time = now + refresh_ms + randomint( 2000 );
        }
    }
}

reclaim_dead_wz_bots( max_reclaim )
{
    if ( max_reclaim <= 0 || !isdefined( level.players ) )
        return 0;

    dead_bots = [];
    foreach ( p in level.players )
    {
        if ( !isdefined( p ) || !isbot( p ) )
            continue;
        if ( isalive( p ) )
            continue;
        if ( is_entity_in_gulag( p ) )
            continue;
        if ( isdefined( p.sessionstate ) && p.sessionstate == "playing" )
            continue;
        dead_bots[ dead_bots.size ] = p;
    }

    reclaimed = 0;
    for ( i = 0; i < dead_bots.size && reclaimed < max_reclaim; i++ )
    {
        if ( isdefined( dead_bots[i] ) )
        {
            dead_bots[i] thread bot_drop();
            reclaimed++;
            wait 0.05;
        }
    }

    if ( reclaimed > 0 )
        wait 0.2;

    return reclaimed;
}

spawn_bot_batch( req_count, diff_idx, team_mode, announce )
{
    is_wz = is_warzone_gametype();
    if ( is_wz )
        apply_warzone_stability_guards();

    max_clients = get_safe_max_clients();
    cur_players = 0;
    if ( isdefined( level.players ) )
        cur_players = level.players.size;

    avail_lobby = max_clients - cur_players - get_pending_bots();
    cap_bots = get_effective_bot_cap( is_wz );
    cur_bots = count_all_bot_entities();
    avail_cap = cap_bots - cur_bots - get_pending_bots();

    avail = avail_lobby;
    capped_by_wz = 0;
    if ( avail_cap < avail )
    {
        avail = avail_cap;
        capped_by_wz = 1;
    }

    // In Warzone, eliminated spectator bots still occupy bot cap slots; reclaim
    // them automatically when the player requests more bots.
    if ( is_wz && avail < req_count )
    {
        needed = req_count - avail;
        reclaimed = reclaim_dead_wz_bots( needed );
        if ( reclaimed > 0 )
        {
            cur_players = 0;
            if ( isdefined( level.players ) )
                cur_players = level.players.size;
            avail_lobby = max_clients - cur_players - get_pending_bots();
            cur_bots = count_all_bot_entities();
            avail_cap = cap_bots - cur_bots - get_pending_bots();
            avail = avail_lobby;
            capped_by_wz = 0;
            if ( avail_cap < avail )
            {
                avail = avail_cap;
                capped_by_wz = 1;
            }
        }
    }

    if ( avail <= 0 )
    {
        if ( announce )
        {
            if ( is_wz && capped_by_wz )
                iprintlnbold( "^3Warzone bot cap reached (" + cur_bots + "/" + cap_bots + ") - adjust WZ Cap in Bot Manager" );
            else
                iprintlnbold( "^1Lobby is full (" + cur_players + "/" + max_clients + ")" );
        }
        return 0;
    }

    count = req_count;
    clamped = 0;
    if ( count > avail )
    {
        count = avail;
        clamped = 1;
    }
    if ( count <= 0 )
        return 0;

    team_str = resolve_spawn_team( team_mode );
    enqueue_bot_spawns( count, diff_idx, team_str );

    if ( announce )
    {
        noun = "bots";
        if ( count == 1 )
            noun = "bot";
        dlabel = get_difficulty_name( diff_idx );
        dcolor = get_difficulty_color( diff_idx );
        if ( clamped && is_wz && capped_by_wz )
            iprintlnbold( "^'spawning ^*" + count + " " + dcolor + dlabel + " ^'" + noun + " ^3(WZ cap " + cap_bots + ")" );
        else
            iprintlnbold( "^'spawning ^*" + count + " " + dcolor + dlabel + " ^'" + noun );
    }

    return count;
}

is_warzone_gametype()
{
    gt = getdvar( "g_gametype", "" );
    return gt == "br" || gt == "brtdm" || gt == "plunder" || gt == "risk" || gt == "arm";
}

get_effective_bot_cap( is_wz )
{
    max_clients = get_safe_max_clients();
    lobby_bot_cap = max_clients - 1;
    if ( lobby_bot_cap < 1 )
        lobby_bot_cap = 1;

    if ( !is_wz )
        return lobby_bot_cap;

    wz_cap = getdvarint( "botmaxwz", 12 );
    if ( wz_cap <= 0 || wz_cap > lobby_bot_cap )
        return lobby_bot_cap;
    return wz_cap;
}

enqueue_bot_spawns( count, diff_idx, team_str )
{
    if ( !isdefined( level.bot_spawn_queue ) )
        level.bot_spawn_queue = [];

    offset = randomint( 4 );
    for ( i = 0; i < count; i++ )
    {
        item = spawnstruct();
        if ( diff_idx == 4 )
            item.diff_idx = ( i + offset ) % 4;
        else
            item.diff_idx = diff_idx;
        item.team_str = team_str;
        level.bot_spawn_queue[ level.bot_spawn_queue.size ] = item;
    }

    level.bots_pending = level.bot_spawn_queue.size;
    setdvar( "bots_stat_pending", get_pending_bots() );

    if ( !isdefined( level.bot_spawn_running ) || !level.bot_spawn_running )
    {
        level.bot_spawn_running = 1;
        level thread bot_spawn_worker();
    }
}

is_br_airborne_or_infil( host )
{
    if ( !isdefined( host ) || !isalive( host ) )
        return 1;
    if ( isdefined( host.sessionstate ) && host.sessionstate != "playing" )
        return 1;
    if ( is_entity_in_gulag( host ) )
        return 1;
    if ( isdefined( host.infil ) && host.infil )
        return 1;
    if ( isdefined( host.in_infil ) && host.in_infil )
        return 1;
    if ( isdefined( level.br_infil_active ) && level.br_infil_active )
        return 1;
    if ( isdefined( level.infils_active ) && level.infils_active )
        return 1;
    if ( isdefined( level.infilstruct ) && isdefined( level.infilstruct.infilactive ) && level.infilstruct.infilactive )
        return 1;
    if ( !isdefined( host.origin ) )
        return 1;
    if ( host isskydiving() || host isparachuting() )
        return 1;
    return 0;
}

is_br_transitioning()
{
    host = get_host_player();
    if ( is_br_airborne_or_infil( host ) )
        return 1;
    if ( !host isonground() )
        return 1;
    return 0;
}

wait_for_safe_spawn_frame( is_wz )
{
    if ( !is_wz )
        return 1;

    // Never spawn bots while the host is airborne, skydiving, parachuting,
    // dead/spectating, in the Gulag, or in a BR infil transition, and require
    // a brief grounded settle (~1.5 s) so mp_don4_cg_* transient collision
    // around the host finishes loading before Havok queries run.
    stable_ticks = 0;
    for ( ;; )
    {
        if ( !isdefined( level.bot_spawn_queue ) || level.bot_spawn_queue.size <= 0 )
            return 0;

        if ( is_br_transitioning() )
        {
            stable_ticks = 0;
            wait 0.25;
            continue;
        }

        if ( isdefined( level.wz_host_ground_since ) && level.wz_host_ground_since > 0 && ( gettime() - level.wz_host_ground_since ) >= 1500 )
            return 1;

        stable_ticks++;
        if ( stable_ticks >= 6 )
            return 1;

        wait 0.25;
    }
}

bot_spawn_worker()
{
    level endon( "game_ended" );
    level endon( "bots_cancel_spawn" );

    is_wz = is_warzone_gametype();
    // In Warzone, strictly serialize spawns (await each bot + immediate safe
    // relocation, paced 0.50 s apart) so Mem_Paged and Havok transient
    // collision pools never spike concurrently. Keep MP snappy at 0.05 s.
    spawn_delay = 0.05;
    if ( is_wz )
        spawn_delay = 0.50;

    while ( isdefined( level.bot_spawn_queue ) && level.bot_spawn_queue.size > 0 )
    {
        if ( !wait_for_safe_spawn_frame( is_wz ) )
            break;

        if ( !isdefined( level.bot_spawn_queue ) || level.bot_spawn_queue.size <= 0 )
            break;

        max_clients = get_safe_max_clients();
        cur_players = 0;
        if ( isdefined( level.players ) )
            cur_players = level.players.size;
        cap_bots = get_effective_bot_cap( is_wz );
        cur_bots = count_all_bot_entities();
        in_flight = 0;
        if ( isdefined( level.bots_in_flight ) && level.bots_in_flight > 0 )
            in_flight = level.bots_in_flight;

        if ( ( cur_players + in_flight ) >= max_clients || ( cur_bots + in_flight ) >= cap_bots )
        {
            level.bot_spawn_queue = [];
            break;
        }

        item = level.bot_spawn_queue[0];
        next_q = [];
        for ( i = 1; i < level.bot_spawn_queue.size; i++ )
            next_q[ next_q.size ] = level.bot_spawn_queue[i];
        level.bot_spawn_queue = next_q;

        level.bots_pending = level.bot_spawn_queue.size;
        setdvar( "bots_stat_pending", get_pending_bots() );

        if ( is_wz )
            spawn_single_bot_tracked( item.team_str, item.diff_idx, 1 );
        else
            level thread spawn_single_bot_tracked( item.team_str, item.diff_idx, 0 );

        if ( level.bot_spawn_queue.size > 0 )
            wait spawn_delay;
    }

    level.bot_spawn_running = 0;
    level.bots_pending = 0;
    setdvar( "bots_stat_pending", get_pending_bots() );
}

relocate_fresh_wz_bot( bot, diff_idx )
{
    if ( !isdefined( bot ) || !isbot( bot ) )
        return;

    // Wait briefly for the freshly spawned bot to enter "playing" so we can
    // immediately move it inside the host's loaded CLOSEST collision ring
    // (1200..3200 units) instead of letting it run Havok physics/raycasts
    // kilometers away in unloaded mp_don4_cg_* tiles.
    alive_wait = 0;
    while ( alive_wait < 10 )
    {
        if ( !isdefined( bot ) )
            return;
        if ( isalive( bot ) && ( !isdefined( bot.sessionstate ) || bot.sessionstate == "playing" ) )
            break;
        if ( is_br_airborne_or_infil( get_host_player() ) )
            return;
        wait 0.1;
        alive_wait++;
    }

    if ( !isdefined( bot ) || !isalive( bot ) || is_entity_in_gulag( bot ) )
        return;
    if ( isdefined( bot.sessionstate ) && bot.sessionstate != "playing" )
        return;

    host = get_host_player();
    if ( is_br_airborne_or_infil( host ) )
        return;

    anchor = undefined;
    if ( host isonground() )
    {
        anchor = host.origin;
    }
    else if ( isdefined( level.wz_last_ground_origin ) && distance2d( host.origin, level.wz_last_ground_origin ) <= 1000 && abs( host.origin[2] - level.wz_last_ground_origin[2] ) <= 300 )
    {
        anchor = level.wz_last_ground_origin;
    }
    if ( !isdefined( anchor ) )
        return;

    pos = find_wz_navmesh_point_near( anchor, 1200, 3200 );
    if ( !isdefined( pos ) )
        return;

    if ( bot isskydiving() || bot isparachuting() || ( isdefined( bot.origin ) && ( bot.origin[2] - anchor[2] ) > 3000 ) )
        bot unlink();

    now = gettime();
    bot setorigin( pos + ( 0, 0, 12 ) );
    bot botclearscriptgoal();
    bot.sil_has_goal = 0;
    bot.sil_stuck_checks = 0;
    bot.sil_prev_pos = pos;
    bot.sil_last_reloc = now;
    bot.sil_next_goal_time = now + 800;
    ensure_wz_bot_armed( bot, diff_idx, host );
}

spawn_single_bot_tracked( team_str, diff_idx, is_wz )
{
    level endon( "game_ended" );
    level endon( "bots_cancel_spawn" );
    if ( !isdefined( is_wz ) )
        is_wz = is_warzone_gametype();
    if ( !isdefined( level.bots_in_flight ) )
        level.bots_in_flight = 0;
    level.bots_in_flight++;
    setdvar( "bots_stat_pending", get_pending_bots() );

    before = count_all_bot_entities();
    api_diff = get_difficulty_api_name( diff_idx );
    level thread scripts\mp\bots\bots::spawn_bots( 1, team_str, undefined, undefined, undefined, api_diff );

    waited = 0;
    while ( waited < 15 )
    {
        wait 0.1;
        waited++;
        if ( count_all_bot_entities() > before )
            break;
    }

    spawned_bots = [];
    if ( isdefined( level.players ) )
    {
        foreach ( p in level.players )
        {
            if ( !isdefined( p ) || !isbot( p ) )
                continue;
            if ( !isdefined( p.sil_diff_idx ) )
            {
                configure_bot_combat_profile( p, diff_idx );
                p.sil_profile_applied = 1;
                spawned_bots[ spawned_bots.size ] = p;
            }
        }
    }

    if ( is_wz && spawned_bots.size > 0 )
    {
        foreach ( bot in spawned_bots )
            relocate_fresh_wz_bot( bot, diff_idx );
    }

    if ( level.bots_in_flight > 0 )
        level.bots_in_flight--;
    setdvar( "bots_stat_pending", get_pending_bots() );
}

cancel_pending_spawns()
{
    level notify( "bots_cancel_spawn" );
    level.bot_spawn_queue = [];
    level.bot_spawn_running = 0;
    level.bots_pending = 0;
    level.bots_in_flight = 0;
    setdvar( "bots_stat_pending", get_pending_bots() );
}

get_pending_bots()
{
    pending = 0;
    if ( isdefined( level.bots_pending ) && level.bots_pending > 0 )
        pending += level.bots_pending;
    if ( isdefined( level.bots_in_flight ) && level.bots_in_flight > 0 )
        pending += level.bots_in_flight;
    return pending;
}

remove_bots_filtered( max_remove, team_mode )
{
    if ( !isdefined( level.players ) )
        return 0;

    host_team = get_host_team();
    candidates = [];

    foreach ( p in level.players )
    {
        if ( !isdefined( p ) || !isbot( p ) )
            continue;
        if ( !isdefined( p.connected ) || !p.connected )
            continue;

        if ( team_mode == 1 )
        {
            if ( isdefined( host_team ) && isdefined( p.team ) && p.team == host_team )
                continue;
        }
        else if ( team_mode == 2 )
        {
            if ( !isdefined( host_team ) || !isdefined( p.team ) || p.team != host_team )
                continue;
        }
        else if ( team_mode == 3 )
        {
            if ( !isdefined( p.team ) || p.team != "allies" )
                continue;
        }
        else if ( team_mode == 4 )
        {
            if ( !isdefined( p.team ) || p.team != "axis" )
                continue;
        }

        candidates[ candidates.size ] = p;
    }

    remaining = max_remove;
    removed = 0;

    for ( i = candidates.size - 1; i >= 0; i-- )
    {
        if ( remaining <= 0 )
            break;

        if ( isdefined( candidates[i] ) )
        {
            candidates[i] thread bot_drop();
            removed++;
            remaining--;
            wait 0.05;
        }
    }

    return removed;
}

apply_difficulty_to_active_bots( diff_idx )
{
    if ( !isdefined( level.players ) )
        return 0;

    is_wz = is_warzone_gametype();
    host = get_host_player();
    updated = 0;
    offset = randomint( 4 );

    foreach ( p in level.players )
    {
        if ( !isdefined( p ) || !isbot( p ) )
            continue;
        if ( !isdefined( p.connected ) || !p.connected )
            continue;

        idx = diff_idx;
        if ( idx == 4 )
            idx = ( updated + offset ) % 4;

        configure_bot_combat_profile( p, idx );
        p.sil_profile_applied = 1;
        p.sil_next_goal_time = 0;
        if ( is_wz && isalive( p ) && !p isskydiving() && !p isparachuting() )
            ensure_wz_bot_armed( p, idx, host );
        updated++;
    }

    return updated;
}

apply_bot_preset( preset )
{
    cancel_pending_spawns();
    reset_bot_modifiers();
    setdvar( "botautofill", 0 );

    existing = count_all_bot_entities();
    if ( existing > 0 )
    {
        remove_bots_filtered( 999, 0 );
        wait 0.4;
    }

    is_wz = is_warzone_gametype();

    if ( preset == 1 )
    {
        setdvar( "botdifficulty", 0 );
        setdvar( "botteam", 0 );
        spawn_bot_batch( 6, 0, 0, 0 );
        iprintlnbold( "^5Preset: ^*Warmup ^'(6 Recruit)" );
    }
    else if ( preset == 2 )
    {
        cnt = 15;
        if ( is_wz )
            cnt = 10;
        setdvar( "botdifficulty", 1 );
        setdvar( "botteam", 0 );
        spawn_bot_batch( cnt, 1, 0, 0 );
        iprintlnbold( "^2Preset: ^*Active Match ^'(" + cnt + " Regular)" );
    }
    else if ( preset == 3 )
    {
        cnt = 25;
        if ( is_wz )
            cnt = 12;
        setdvar( "botdifficulty", 3 );
        setdvar( "botteam", 0 );
        spawn_bot_batch( cnt, 3, 0, 0 );
        iprintlnbold( "^1Preset: ^*Veteran Chaos ^'(" + cnt + " Veteran)" );
    }
    else if ( preset == 4 )
    {
        cnt = 10;
        setdvar( "botdifficulty", 0 );
        setdvar( "botteam", 0 );
        setdvar( "botmod_noattack", 1 );
        setdvar( "botmod_nogrenade", 1 );
        setdvar( "botmod_nostreaks", 1 );
        apply_bot_modifiers_from_bridge();
        spawn_bot_batch( cnt, 0, 0, 0 );
        iprintlnbold( "^3Preset: ^*Aim Practice ^'(" + cnt + " Pacifist)" );
    }
}

reset_bot_modifiers()
{
    setdvar( "botmod_ai", 0 );
    setdvar( "botmod_noattack", 0 );
    setdvar( "botmod_nomove", 0 );
    setdvar( "botmod_nogrenade", 0 );
    setdvar( "botmod_nostreaks", 0 );
    setdvar( "botmod_notarget", 0 );
    setdvar( "botmod_god", 0 );
    setdvar( "botmod_skipcam", 0 );
    apply_bot_modifiers_from_bridge();
}

announce_removed( count )
{
    noun = "bots";
    if ( count == 1 )
        noun = "bot";
    iprintlnbold( "^1removed ^*" + count + " ^1" + noun );
}

resolve_spawn_team( team_mode )
{
    gt = getdvar( "g_gametype", "" );
    host_team = get_host_team();

    if ( team_mode == 2 )
    {
        if ( isdefined( host_team ) && host_team != "spectator" && host_team != "none" )
            return host_team;
        return "autoassign";
    }

    // Pure Warzone Battle Royale uses dynamic squad teams (team_1..team_150),
    // not classic allies/axis; autoassign prevents invalid team placement.
    if ( gt == "br" )
        return "autoassign";

    if ( team_mode == 3 )
        return "allies";
    if ( team_mode == 4 )
        return "axis";

    if ( team_mode == 1 )
    {
        if ( isdefined( host_team ) )
        {
            if ( host_team == "allies" )
                return "axis";
            if ( host_team == "axis" )
                return "allies";
        }
        return "autoassign";
    }

    return "autoassign";
}

get_host_player()
{
    if ( !isdefined( level.players ) )
        return undefined;

    foreach ( p in level.players )
    {
        if ( isdefined( p ) && !isbot( p ) )
            return p;
    }

    return undefined;
}

get_host_team()
{
    host = get_host_player();
    if ( isdefined( host ) && isdefined( host.team ) )
        return host.team;
    return undefined;
}

count_active_bots()
{
    if ( !isdefined( level.players ) )
        return 0;

    total = 0;
    foreach ( p in level.players )
    {
        if ( !isdefined( p ) || !isbot( p ) )
            continue;
        if ( !isdefined( p.connected ) || !p.connected )
            continue;
        total++;
    }
    return total;
}

count_all_bot_entities()
{
    if ( !isdefined( level.players ) )
        return 0;

    total = 0;
    foreach ( p in level.players )
    {
        if ( isdefined( p ) && isbot( p ) )
            total++;
    }
    return total;
}

get_safe_max_clients()
{
    max_clients = getdvarint( "sv_maxclients", 150 );
    if ( max_clients < 12 )
        max_clients = 150;
    return max_clients;
}

get_difficulty_name( idx )
{
    switch ( idx )
    {
        case 0:
            return "Recruit";
        case 1:
            return "Regular";
        case 2:
            return "Hardened";
        case 3:
            return "Veteran";
        case 4:
            return "Mixed";
        default:
            return "Recruit";
    }
}

get_difficulty_api_name( idx )
{
    switch ( idx )
    {
        case 0:
            return "recruit";
        case 1:
            return "regular";
        case 2:
            return "hardened";
        case 3:
            return "veteran";
        default:
            return "recruit";
    }
}

get_difficulty_color( idx )
{
    switch ( idx )
    {
        case 0:
            return "^5";
        case 1:
            return "^2";
        case 2:
            return "^3";
        case 3:
            return "^1";
        case 4:
            return "^6";
        default:
            return "^5";
    }
}

bot_drop()
{
    level endon( "game_ended" );
    if ( !isdefined( self ) || !isbot( self ) )
        return;

    if ( isdefined( self.entity_number ) )
        kick( self.entity_number, "EXE/PLAYERKICKED" );
    else
        kick( self getentitynumber(), "EXE/PLAYERKICKED" );
    wait 1;
}
