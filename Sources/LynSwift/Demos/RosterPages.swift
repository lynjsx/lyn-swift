import Foundation

extension RosterDemo {
    static let darkCssHead = "<style>:root{--bg:#0b1120;--surface:#111827;--surface-2:#1e293b;--border:#263248;--text:#f1f5f9;--muted:#94a3b8;--accent:#6366f1;--accent-soft:rgba(99,102,241,.18);--shadow:0 10px 30px rgba(0,0,0,.45)}</style>"

    static func registerPages(routes: RouteTable) {
        routes.setRootLayout("RosterLayout")
        routes.setNotFound("RosterNotFound")

        registerLayout()
        registerIndexPage()
        registerRequestsPage()
        registerStaffPage()
        registerAnalyticsPage()
        registerJobsPage()
        registerLoginPage()
        registerNotFoundPage()

        routes.addPage(PageRoute(pattern: "/", componentName: "RosterIndex", layouts: ["RosterLayout"], sourceFile: "ui/pages/index.lyns"))
        routes.addPage(PageRoute(pattern: "/requests", componentName: "RosterRequests", layouts: ["RosterLayout"], sourceFile: "ui/pages/requests.lyns"))
        routes.addPage(PageRoute(pattern: "/staff", componentName: "RosterStaff", layouts: ["RosterLayout"], sourceFile: "ui/pages/staff.lyns"))
        routes.addPage(PageRoute(pattern: "/analytics", componentName: "RosterAnalytics", layouts: ["RosterLayout"], sourceFile: "ui/pages/analytics.lyns"))
        routes.addPage(PageRoute(pattern: "/jobs/{jobId}", componentName: "RosterJobs", layouts: ["RosterLayout"], sourceFile: "ui/pages/jobs.lyns", paramTypes: ["jobId": .int]))
        routes.addPage(PageRoute(pattern: "/login", componentName: "RosterLogin", layouts: ["RosterLayout"], sourceFile: "ui/pages/login.lyns"))
    }

    // MARK: - 1. Layout Shell

    private static func registerLayout() {
        let js = """
        window.__lyn&&window.__lyn.register("RosterLayout",{
          context:{theme:"theme",toast:"toast"},
          nav:true,
          live:true,
          page:[
            {kind:"head",fn:(s)=>s.theme==="dark"?'<meta name="theme-color" content="#0f172a">'+`\(darkCssHead)`:'<meta name="theme-color" content="#f8fafc">'}
          ],
          blocks:{
            0:(s,p)=>{
              const h=__pe.h;
              const path=location.pathname;
              if(path==="/login") return null;
              const u=p.user;
              const accounts=(p.accounts||[]).slice(0,5);
              const pending=Number(s.pending||0);
              return h("aside",{class:"sidebar"},
                h("div",{class:"brand"},
                  h("div",{class:"brand-mark"},"SG"),
                  h("div",null,h("div",{class:"brand-name"},"ShiftGrid"),h("div",{class:"brand-sub"},"Zero-JS Lyn Roster"))
                ),
                h("nav",{class:"nav-list"},
                  h("a",{class:"nav-item"+(path==="/"?" active":""),href:"/"},h("span",{class:"nav-ic"},"▦"),"Weekly Roster"),
                  h("a",{class:"nav-item"+(path==="/requests"?" active":""),href:"/requests"},h("span",{class:"nav-ic"},"⇄"),"Swaps & Time Off",pending>0?h("span",{class:"nav-badge"},String(pending)):null),
                  h("a",{class:"nav-item"+(path==="/staff"?" active":""),href:"/staff"},h("span",{class:"nav-ic"},"◎"),"Staff & Depts"),
                  h("a",{class:"nav-item"+(path==="/analytics"?" active":""),href:"/analytics"},h("span",{class:"nav-ic"},"◩"),"Budget & Payroll")
                ),
                h("div",{class:"sidebar-spacer"}),
                h("div",{class:"sidebar-tools"},
                  h("button",{type:"button",class:"btn btn-ghost btn-sm",onClick:(s,p,_ev)=>{s.theme=s.theme==="dark"?"light":"dark";}},s.theme==="dark"?"☀ Switch to Light":"☾ Switch to Dark"),
                  h("a",{class:"btn btn-ghost btn-sm",href:"/_lyn/studio","data-reload":""},"⚙ Lyn Studio"),
                  h("a",{class:"btn btn-ghost btn-sm",href:"/_lyn/admin","data-reload":""},"🛡 Admin Console")
                ),
                u?h("div",{class:"persona-box"},
                  h("div",{class:"persona-row"},
                    h("span",{class:"avatar"},p.userInitials||"U"),
                    h("div",{class:"persona-meta"},
                      h("div",{class:"persona-name"},u.name),
                      h("div",{class:"persona-role"},String(u.role||"").toUpperCase()+" · "+(u.title||""))
                    )
                  ),
                  h("div",{class:"persona-actions"},
                    h("button",{type:"button",class:"btn btn-ghost btn-sm",onClick:(s,p,_ev)=>{s.switcherOpen=!s.switcherOpen;}},"Switch Role"),
                    h("button",{type:"button",class:"btn btn-ghost btn-sm",onClick:async(s,p,_ev)=>{await window.__lyn.callServer("sign_out_employee",[]);window.__lyn.navigate("/login",{reload:true});}},"Sign Out")
                  ),
                  s.switcherOpen?h("div",{class:"persona-list"},
                    ...accounts.map(acc=>h("button",{type:"button",class:"persona-opt"+(Number(acc.id)===Number(u.id)?" current":""),onClick:async(s,p,_ev)=>{await window.__lyn.callServer("switch_persona",[Number(acc.id)]);window.__lyn.navigate(location.pathname+location.search,{reload:true});}},
                      h("strong",null,acc.name),h("span",{class:"muted small"},String(acc.role||"").toUpperCase())
                    ))
                  ):null
                ):h("div",{class:"persona-box"},h("a",{class:"btn btn-primary btn-block",href:"/login"},"Sign In"))
              );
            },
            1:(s)=>s.toast?__pe.h("div",{class:"toast",style:{"z-index":String(__pe.swift.z_index("toast"))}},__pe.h("span",null,s.toast),__pe.h("button",{type:"button",class:"toast-close",onClick:(s,p,_ev)=>{s.toast="";}},"×")):null
          }
        });
        """
        ComponentRegistry.register(ComponentRegistry.Entry(
            name: "RosterLayout",
            renderer: { props, ctx in
                Page.title("ShiftGrid — Lyn Employee Shift Roster")
                Page.head("<link rel=\"stylesheet\" href=\"/style.css\">")
                let theme = try ctx.context("theme", key: "theme", defaultValue: .string("light"))
                _ = try ctx.context("toast", key: "toast", defaultValue: .string(""))
                let pending = pendingApprovalsCount()
                _ = ctx.live("pending", channel: "swap_requests", initial: .int(Int64(pending)), rpc: "pending_approvals_count")
                _ = ctx.state("switcherOpen", initial: .bool(false))
                if theme.stringValue == "dark" {
                    Page.head("<meta name=\"theme-color\" content=\"#0f172a\">\(darkCssHead)")
                } else {
                    Page.head("<meta name=\"theme-color\" content=\"#f8fafc\">")
                }
                let u = currentPersona()
                ctx.setProp("user", u.map { .object($0) } ?? .null)
                ctx.setProp("userInitials", .string(u.map { DemoBootstrap.initials($0["name"]?.stringValue ?? "U") } ?? ""))
                ctx.setProp("accounts", .array(demoAccounts().map { .object($0) }))

                let isLogin = Page.path() == "/login"
                let children = props["children"]?.stringValue ?? ""
                return """
                <div class="\(isLogin ? "app-shell auth-shell" : "app-shell")">
                  \(ctx.reactiveBlock(0, isLogin ? "" : renderSidebarSsr(user: u, pending: pending)))
                  <main class="\(isLogin ? "main-area auth-main" : "main-area")">\(children)</main>
                  \(ctx.reactiveBlock(1, ""))
                </div>
                """
            },
            minifiedJs: js,
            isInteractive: true,
            sourceFile: "ui/pages/layout.lyns"
        ))
    }

    private static func renderSidebarSsr(user: [String: LynValue]?, pending: Int) -> String {
        let badge = pending > 0 ? "<span class=\"nav-badge\">\(pending)</span>" : ""
        return """
        <aside class="sidebar">
          <div class="brand"><div class="brand-mark">SG</div><div><div class="brand-name">ShiftGrid</div><div class="brand-sub">Zero-JS Lyn Roster</div></div></div>
          <nav class="nav-list">
            <a class="nav-item" href="/"><span class="nav-ic">▦</span>Weekly Roster</a>
            <a class="nav-item" href="/requests"><span class="nav-ic">⇄</span>Swaps &amp; Time Off\(badge)</a>
            <a class="nav-item" href="/staff"><span class="nav-ic">◎</span>Staff &amp; Depts</a>
            <a class="nav-item" href="/analytics"><span class="nav-ic">◩</span>Budget &amp; Payroll</a>
          </nav>
        </aside>
        """
    }

    // MARK: - 2. Index (`/`) — Weekly Grid + Coverage + Holidays + Compliance Shift Modal

    private static func registerIndexPage() {
        let js = """
        window.__lyn&&window.__lyn.register("RosterIndex",{
          context:{toast:"toast"},
          live:true,
          page:[
            {kind:"title",fn:(s)=>{const r=s.roster||{};const op=(r.summary&&r.summary.open)||0;return (op>0?"("+op+" open) ":"")+"Roster "+(r.weekLabel||"")+" · "+(s.deptFilter||"ALL")+" — ShiftGrid";}}
          ],
          calls:[
            {vars:{data:"forecast",status:"fStatus",error:"fErr",loading:"fLoad"},lazy:false,url:(s)=>"/api/roster/forecast?week="+encodeURIComponent((s.roster&&s.roster.week)||""),method:()=>"GET"},
            {vars:{data:"holidays",status:"hStatus",error:"hErr",loading:"hLoad"},lazy:false,url:(s)=>"/api/holidays?year="+String((s.roster&&s.roster.year)||2026)+"&country="+encodeURIComponent(s.country||"US"),method:()=>"GET"},
            {vars:{data:"extHolidays",status:"ehStatus",error:"ehErr",loading:"ehLoad"},lazy:true,url:(s)=>"https://date.nager.at/api/v3/PublicHolidays/"+String((s.roster&&s.roster.year)||2026)+"/"+encodeURIComponent(s.country||"US"),method:()=>"GET"}
          ],
          events:[
            {el:0,event:"mount",fn:(s)=>{
              const onPop=(e)=>{
                const u=new URL(location.href);
                if(u.pathname!=="/") return;
                const wk=u.searchParams.get("week")||"";
                if(wk&&wk!==((s.roster&&s.roster.week)||"")) return;
                e.preventDefault();
                s.deptFilter=u.searchParams.get("dept")||"ALL";
                s.search=u.searchParams.get("q")||"";
                s.activeView=u.searchParams.get("view")||"grid";
              };
              const onKey=(e)=>{if(e.key==="Escape"&&s.modalOpen){__pe.swift.z_index_release("modal",s.modalZ);s.modalOpen=false;}};
              document.addEventListener("lyn:popstate",onPop);
              document.addEventListener("keydown",onKey);
              return ()=>{document.removeEventListener("lyn:popstate",onPop);document.removeEventListener("keydown",onKey);};
            }}
          ],
          blocks:{
            0:(s,p)=>{
              const h=__pe.h;
              const r=s.roster||{days:[],departments:[],employees:[],openShifts:{},coverage:[],summary:{}};
              const sum=r.summary||{};
              const fc=s.forecast||{};
              const isMgr=!!p.isManager;
              const hols=(Array.isArray(s.extHolidays)&&s.extHolidays.length>0)?s.extHolidays:(Array.isArray(s.holidays)?s.holidays:[]);
              const holidayFor=(iso)=>hols.find(x=>x&&x.date===iso)||null;

              const syncUrl=(d,sq,v,rep)=>{
                const qs=new URLSearchParams();
                if(r.week) qs.set("week",r.week);
                if(d&&d!=="ALL") qs.set("dept",d);
                if(sq) qs.set("q",sq);
                if(v&&v!=="grid") qs.set("view",v);
                window.__lyn.navigate("/?"+qs.toString(),{shallow:true,replace:!!rep});
              };

              const refresh=async(s)=>{
                s.roster=await window.__lyn.callServer("list_week_roster",[r.week||""]);
                if(s.__call) s.__call(0);
              };

              const checkPreview=async(s,eid,wd,st,et,brk,igId)=>{
                s.compliance=await window.__lyn.callServer("preview_shift_conflicts",[Number(eid||0),wd,st,et,Number(brk||30),Number(igId||0)]);
              };

              const openModal=(s,opts)=>{
                s.mId=Number(opts.id||0);
                s.mEmpId=String(opts.employee_id||0);
                s.mDeptId=String(opts.department_id||(r.departments[0]&&r.departments[0].id)||1);
                s.mDate=opts.work_date||(r.days[0]&&r.days[0].date)||"";
                s.mStart=opts.start_time||"07:00";
                s.mEnd=opts.end_time||"15:30";
                s.mBreak=String(opts.break_mins??30);
                s.mType=opts.shift_type||"morning";
                s.mStatus=opts.status||(Number(opts.employee_id||0)>0?"draft":"open");
                s.mNotes=opts.notes||"";
                s.mErr="";
                s.modalZ=__pe.swift.z_index_next("modal");
                s.modalOpen=true;
                checkPreview(s.mEmpId,s.mDate,s.mStart,s.mEnd,s.mBreak,s.mId);
              };

              const closeModal=(s)=>{__pe.swift.z_index_release("modal",s.modalZ);s.modalOpen=false;};

              const visibleEmps=(r.employees||[]).filter(e=>{
                if(s.deptFilter&&s.deptFilter!=="ALL"&&e.dept_code!==s.deptFilter) return false;
                if(s.search){
                  const q=s.search.toLowerCase();
                  if(!((e.name||"")+" "+(e.title||"")+" "+(e.skills||"")).toLowerCase().includes(q)) return false;
                }
                return true;
              });

              const comp=s.compliance||{hard:[],warnings:[],hours:8};
              const hasHard=(comp.hard||[]).length>0;

              return h("div",{class:"page"},
                h("header",{class:"page-head"},
                  h("div",{class:"week-nav"},
                    h("a",{class:"btn btn-ghost btn-sm",href:"/?week="+encodeURIComponent(r.prevWeek||"")},"← Prev"),
                    h("h1",{class:"week-title"},r.weekLabel||""),
                    h("a",{class:"btn btn-ghost btn-sm",href:"/?week="+encodeURIComponent(r.nextWeek||"")},"Next →"),
                    h("a",{class:"btn btn-ghost btn-sm",href:"/"},"This Week")
                  ),
                  h("div",{class:"head-actions"},
                    isMgr?__pe.frag(
                      h("button",{type:"button",class:"btn btn-ghost btn-sm",onClick:async(s,p,_ev)=>{const res=await window.__lyn.callServer("copy_previous_week",[r.week]);await refresh(s);s.toast="Copied "+res.copied+" shift(s) ("+res.skipped+" skipped)";}},"⧉ Copy Prev Week"),
                      h("button",{type:"button",class:"btn btn-ghost btn-sm",disabled:s.autoLoading,onClick:async(s,p,_ev)=>{
                        s.autoLoading=true;
                        try{const d=await window.__lyn.callServer("dispatch_auto_schedule",[r.week]);await window.__lyn.callServer("process_queued_jobs",[3]);s.autoJobId=Number(d.jobId||0);await refresh(s);s.toast="Auto-fill job #"+s.autoJobId+" completed";}
                        finally{s.autoLoading=false;}
                      }},s.autoLoading?"Auto-Filling...":"⚡ Auto-Fill Open Shifts"),
                      h("button",{type:"button",class:"btn btn-ghost btn-sm",onClick:async(s,p,_ev)=>{const cnt=await window.__lyn.callServer("publish_week",[r.week]);await refresh(s);s.toast="Published "+cnt+" draft shift(s)";}},"✓ Publish Drafts ("+String(sum.draft||0)+")"),
                      h("button",{type:"button",class:"btn btn-primary btn-sm",onClick:(s,p,_ev)=>openModal(s,{employee_id:0,status:"open"})},"+ New Shift")
                    ):h("span",{class:"pill pill-info"},"Staff View · Claim open shifts below")
                  )
                ),
                Number(s.autoJobId)>0?h("div",{class:"alert alert-ok row-between"},
                  h("span",null,"Auto-fill background job #"+s.autoJobId+" completed."),
                  h("div",{class:"row-gap"},
                    h("button",{type:"button",class:"btn btn-ghost btn-sm",onClick:refresh},"↻ Sync Grid"),
                    h("a",{class:"btn btn-primary btn-sm",href:"/jobs/"+s.autoJobId},"Inspect Job Report →")
                  )
                ):null,
                h("section",{class:"kpi-strip"},
                  h("div",{class:"kpi-card"},h("div",{class:"kpi-label"},"Assigned Shifts"),h("div",{class:"kpi-val"},String(sum.assigned||0)),h("div",{class:"kpi-sub"},String(sum.published||0)+" published · "+String(sum.draft||0)+" draft")),
                  h("div",{class:"kpi-card"},h("div",{class:"kpi-label"},"Open Shifts"),h("div",{class:"kpi-val text-warn"},String(sum.open||0)),h("div",{class:"kpi-sub"},"Available to claim or auto-fill")),
                  h("div",{class:"kpi-card"},h("div",{class:"kpi-label"},"Weekly Hours & OT"),h("div",{class:"kpi-val"+(Number(sum.overtime||0)>0?" text-danger":"")},String(sum.hours||0)+"h"),h("div",{class:"kpi-sub"},String(sum.overtime||0)+"h overtime (1.5×)")),
                  h("div",{class:"kpi-card"},h("div",{class:"kpi-label"},"Projected Budget"),h("div",{class:"kpi-val"},"$"+Number(fc.projectedCost??sum.cost??0).toLocaleString()),h("div",{class:"kpi-sub"},String(fc.budgetPct??0)+"% of budget · "+String(fc.understaffedDays??0)+" understaffed day(s)"))
                ),
                h("section",{class:"toolbar"},
                  h("div",{class:"dept-pills"},
                    h("button",{type:"button",class:"chip"+(s.deptFilter==="ALL"?" active":""),onClick:(s,p,_ev)=>{s.deptFilter="ALL";syncUrl("ALL",s.search,s.activeView,false);}},"All Depts"),
                    ...(r.departments||[]).map(d=>h("button",{type:"button",class:"chip"+(s.deptFilter===d.code?" active":""),onClick:(s,p,_ev)=>{s.deptFilter=d.code;syncUrl(d.code,s.search,s.activeView,false);}},
                      h("span",{class:"dot",style:{background:d.color}}),d.code
                    ))
                  ),
                  h("div",{class:"toolbar-right"},
                    h("input",{type:"search",class:"search-input",placeholder:"Filter staff, role, skill...",value:s.search||"",onInput:(s,p,e)=>{s.search=e.target.value;syncUrl(s.deptFilter,e.target.value,s.activeView,true);}}),
                    h("select",{class:"compact-select",value:s.country||"US",onChange:(s,p,e)=>{s.country=e.target.value;if(s.__call) s.__call(1,"/api/holidays?year="+String(r.year||2026)+"&country="+encodeURIComponent(e.target.value));}},
                      h("option",{value:"US"},"US Holidays"),h("option",{value:"PH"},"PH Holidays"),h("option",{value:"GB"},"GB Holidays")
                    ),
                    h("button",{type:"button",class:"btn btn-ghost btn-sm",onClick:(s,p,_ev)=>{if(s.__call) s.__call(2);}},"🌐 Sync Nager API"),
                    h("div",{class:"seg"},
                      h("button",{type:"button",class:"seg-btn"+(s.activeView==="grid"?" active":""),onClick:(s,p,_ev)=>{s.activeView="grid";syncUrl(s.deptFilter,s.search,"grid",false);}},"Grid"),
                      h("button",{type:"button",class:"seg-btn"+(s.activeView==="coverage"?" active":""),onClick:(s,p,_ev)=>{s.activeView="coverage";syncUrl(s.deptFilter,s.search,"coverage",false);}},"Coverage")
                    )
                  )
                ),
                s.activeView==="coverage"?h("section",{class:"panel"},
                  h("h2",null,"Daily Staffing Coverage — "+(r.weekLabel||"")),
                  h("div",{class:"cov-grid"},
                    ...(r.coverage||[]).map(c=>{
                      const pct=c.target>0?Math.min(100,Math.round((c.assigned/c.target)*100)):100;
                      return h("div",{class:"cov-card"},
                        h("div",{class:"row-between"},h("strong",null,c.dow+" "+c.label),h("span",{class:"pill "+(c.shortfall>0?"pill-warn":"pill-ok")},String(c.assigned)+" / "+String(c.target))),
                        h("div",{class:"progress-track",style:{margin:"8px 0"}},h("div",{class:"progress-fill"+(c.shortfall>0?" fill-warn":""),style:{width:pct+"%"}})),
                        h("div",{class:"small muted"},c.shortfall>0?(c.shortfall+" short · "+c.open+" open"):"Fully staffed ✓")
                      );
                    })
                  )
                ):h("div",{class:"roster-wrap"},
                  h("table",{class:"roster-table"},
                    h("thead",null,h("tr",null,
                      h("th",{class:"col-emp"},"Employee ("+visibleEmps.length+")"),
                      ...(r.days||[]).map(d=>{
                        const hol=holidayFor(d.date);
                        return h("th",{class:"col-day"+(d.isToday?" today":"")+(d.isWeekend?" weekend":"")},
                          h("div",{class:"day-head"},h("span",{class:"day-dow"},d.dow),h("span",{class:"day-num"},d.label)),
                          hol?h("div",{class:"holiday-pill"},"★ "+(hol.localName||hol.name)):null
                        );
                      })
                    )),
                    h("tbody",null,
                      h("tr",{class:"open-row"},
                        h("td",{class:"emp-cell"},h("strong",null,"Open Shifts"),h("div",{class:"small muted"},"Unassigned slots to claim")),
                        ...(r.days||[]).map(d=>{
                          const list=((r.openShifts&&r.openShifts[d.date])||[]).filter(sh=>s.deptFilter==="ALL"||sh.dept_code===s.deptFilter);
                          return h("td",{class:"shift-cell"},
                            ...list.map(sh=>h("div",{class:"shift-pill shift-open"},
                              h("div",{class:"shift-top"},h("span",{class:"shift-dept",style:{background:sh.dept_color}},sh.dept_code),h("span",{class:"shift-time"},sh.start_time+"–"+sh.end_time)),
                              sh.notes?h("div",{class:"shift-meta"},sh.notes):null,
                              h("div",{class:"shift-actions"},
                                h("button",{type:"button",class:"mini-claim",onClick:async(s,p,_ev)=>{try{const res=await window.__lyn.callServer("claim_open_shift",[Number(sh.id)]);await refresh(s);s.toast="Claimed open shift"+((res&&res.warnings&&res.warnings.length)?" (⚠ "+res.warnings[0]+")":"");}catch(err){s.toast="⚠ "+(err.message||"Cannot claim");}}},"Claim"),
                                isMgr?h("button",{type:"button",class:"mini-btn",onClick:(s,p,_ev)=>openModal(s,sh)},"Assign"):null
                              )
                            )),
                            isMgr?h("button",{type:"button",class:"cell-add",onClick:(s,p,_ev)=>openModal(s,{employee_id:0,work_date:d.date,status:"open"})},"+ Open"):null
                          );
                        })
                      ),
                      ...visibleEmps.map(emp=>h("tr",{key:String(emp.id)},
                        h("td",{class:"emp-cell"},
                          h("div",{class:"emp-top"},
                            h("strong",null,emp.name),
                            Number(emp.overtime_hours)>0?h("span",{class:"pill pill-danger"},"OT +"+emp.overtime_hours+"h"):null
                          ),
                          h("div",{class:"small muted"},emp.dept_code+" · "+emp.title),
                          h("div",{class:"util-row"},
                            h("div",{class:"util-bar"},h("div",{class:"util-fill"+(Number(emp.util_pct)>100?" over":""),style:{width:String(Math.min(100,Number(emp.util_pct||0)))+"%"}})),
                            h("span",{class:"small muted"},String(emp.week_hours||0)+"/"+String(emp.max_hours_week||40)+"h")
                          )
                        ),
                        ...(r.days||[]).map(d=>{
                          const offType=emp.off&&emp.off[d.date];
                          const shList=(emp.shifts&&emp.shifts[d.date])||[];
                          return h("td",{class:"shift-cell"},
                            offType?h("div",{class:"off-pill"},"⊘ "+String(offType).toUpperCase()+" Approved"):null,
                            ...shList.map(sh=>h("div",{
                              class:"shift-pill shift-"+(sh.shift_type||"morning")+(sh.status==="draft"?" shift-draft":""),
                              style:{cursor:isMgr?"pointer":"default"},
                              onClick:(s,p,_ev)=>{if(isMgr) openModal(s,sh);}
                            },
                              h("div",{class:"shift-top"},h("span",{class:"shift-dept",style:{background:sh.dept_color}},sh.dept_code),h("span",{class:"shift-time"},sh.start_time+"–"+sh.end_time)),
                              h("div",{class:"shift-meta"},(sh.status==="draft"?"Draft · ":"")+String(sh.hours)+"h"+(sh.notes?" · "+sh.notes:""))
                            )),
                            (isMgr&&!offType)?h("button",{type:"button",class:"cell-add",onClick:(s,p,_ev)=>openModal(s,{employee_id:emp.id,department_id:emp.department_id,work_date:d.date,status:"draft"})},"+"):null
                          );
                        })
                      ))
                    ),
                    h("tfoot",null,h("tr",{class:"coverage-row"},
                      h("td",null,h("strong",null,"Daily Staffing Coverage")),
                      ...(r.coverage||[]).map(c=>h("td",{class:"cov-cell"},
                        h("span",{class:"pill "+(c.shortfall>0?"pill-warn":"pill-ok")},String(c.assigned)+" / "+String(c.target)),
                        h("div",{class:"small muted"},String(c.open)+" open")
                      ))
                    ))
                  )
                ),
                s.modalOpen?h("div",{class:"modal-backdrop",style:{"z-index":String(s.modalZ)},onClick:(s,p,e)=>{if(e.target===e.currentTarget) closeModal(s);}},
                  h("div",{class:"modal-card"},
                    h("div",{class:"modal-head"},h("h2",null,Number(s.mId)>0?"Edit Shift #"+s.mId:"Create Shift"),h("button",{type:"button",class:"btn btn-ghost btn-sm",onClick:closeModal},"×")),
                    s.mErr?h("div",{class:"alert alert-danger"},s.mErr):null,
                    h("form",{class:"stack",onSubmit:async(s,p,e)=>{
                      e.preventDefault();s.mErr="";
                      try{
                        const res=await window.__lyn.callServer("save_shift",[Number(s.mId||0),Number(s.mEmpId||0),Number(s.mDeptId||1),s.mDate,s.mStart,s.mEnd,Number(s.mBreak||30),s.mType,s.mStatus,s.mNotes||""]);
                        closeModal(s);await refresh(s);
                        s.toast="Saved shift"+((res&&res.warnings&&res.warnings.length)?" (⚠ "+res.warnings[0]+")":"");
                      }catch(err){s.mErr=err.message||"Failed to save shift";}
                    }},
                      h("div",{class:"form-grid"},
                        h("label",{class:"field"},h("span",null,"Assigned Employee"),h("select",{value:s.mEmpId,onChange:(s,p,e)=>{s.mEmpId=e.target.value;checkPreview(s,e.target.value,s.mDate,s.mStart,s.mEnd,s.mBreak,s.mId);}},
                          h("option",{value:"0"},"Open / Unassigned"),
                          ...(r.employees||[]).map(e=>h("option",{value:String(e.id)},e.name+" ("+e.week_hours+"/"+e.max_hours_week+"h)"))
                        )),
                        h("label",{class:"field"},h("span",null,"Department"),h("select",{value:s.mDeptId,onChange:(s,p,e)=>{s.mDeptId=e.target.value;}},...(r.departments||[]).map(d=>h("option",{value:String(d.id)},d.code+" — "+d.name)))),
                        h("label",{class:"field"},h("span",null,"Work Date"),h("select",{value:s.mDate,onChange:(s,p,e)=>{s.mDate=e.target.value;checkPreview(s.mEmpId,e.target.value,s.mStart,s.mEnd,s.mBreak,s.mId);}},...(r.days||[]).map(d=>h("option",{value:d.date},d.dow+" "+d.label)))),
                        h("label",{class:"field"},h("span",null,"Shift Type"),h("select",{value:s.mType,onChange:(s,p,e)=>{s.mType=e.target.value;}},...["morning","afternoon","night","on_call"].map(x=>h("option",{value:x},x)))),
                        h("label",{class:"field"},h("span",null,"Start Time"),h("input",{type:"time",value:s.mStart,onChange:(s,p,e)=>{s.mStart=e.target.value;checkPreview(s.mEmpId,s.mDate,e.target.value,s.mEnd,s.mBreak,s.mId);}})),
                        h("label",{class:"field"},h("span",null,"End Time"),h("input",{type:"time",value:s.mEnd,onChange:(s,p,e)=>{s.mEnd=e.target.value;checkPreview(s.mEmpId,s.mDate,s.mStart,e.target.value,s.mBreak,s.mId);}})),
                        h("label",{class:"field"},h("span",null,"Break (mins)"),h("input",{type:"number",min:"0",max:"180",value:s.mBreak,onChange:(s,p,e)=>{s.mBreak=e.target.value;checkPreview(s.mEmpId,s.mDate,s.mStart,s.mEnd,e.target.value,s.mId);}})),
                        h("label",{class:"field"},h("span",null,"Status"),h("select",{value:s.mStatus,onChange:(s,p,e)=>{s.mStatus=e.target.value;}},...["draft","published","open"].map(x=>h("option",{value:x},x))))
                      ),
                      h("label",{class:"field"},h("span",null,"Notes"),h("input",{value:s.mNotes||"",onInput:(s,p,e)=>{s.mNotes=e.target.value;}})),
                      h("div",{class:"compliance-box"},
                        h("div",{class:"small"},h("strong",null,"Compliance Check: "),"Paid duration ",h("strong",null,String(comp.hours??8)+"h")),
                        ...(comp.hard||[]).map(msg=>h("div",{class:"alert alert-danger",style:{"margin-top":"6px"}},"⛔ "+msg)),
                        ...(comp.warnings||[]).map(msg=>h("div",{class:"alert alert-warn",style:{"margin-top":"6px"}},"⚠ "+msg))
                      ),
                      h("div",{class:"modal-foot"},
                        Number(s.mId)>0?h("button",{type:"button",class:"btn btn-danger btn-sm",onClick:async(s,p,_ev)=>{await window.__lyn.callServer("delete_shift",[Number(s.mId)]);closeModal(s);await refresh(s);s.toast="Deleted shift";}},"Delete Shift"):h("span",null,""),
                        h("div",{class:"row-gap"},
                          h("button",{type:"button",class:"btn btn-ghost",onClick:closeModal},"Cancel"),
                          h("button",{type:"submit",class:"btn btn-primary",disabled:hasHard},Number(s.mId)>0?"Save Changes":"Create Shift")
                        )
                      )
                    )
                  )
                ):null
              );
            }
          }
        });
        """
        ComponentRegistry.register(ComponentRegistry.Entry(
            name: "RosterIndex",
            renderer: { props, ctx in
                guard let u = currentPersona() else { try Page.redirect("/login") }
                let week = props["week"]?.stringValue ?? ""
                let dept = props["dept"]?.stringValue ?? "ALL"
                let q = props["q"]?.stringValue ?? ""
                let view = props["view"]?.stringValue ?? "grid"
                let roster = listWeekRoster(week: week)
                let weekIso = roster["week"]?.stringValue ?? mondayOf()
                let yr = roster["year"]?.intValue ?? 2026
                Page.title("Roster \(roster["weekLabel"]?.stringValue ?? "") — ShiftGrid")

                _ = ctx.live("roster", channel: "shifts", initial: .object(roster), rpc: "list_week_roster", args: [.string(weekIso)])
                _ = try ctx.context("toast", key: "toast", defaultValue: .string(""))
                ctx.registerCall(dataVar: "forecast", statusVar: "fStatus", errorVar: "fErr", loadingVar: "fLoad", progressVar: nil, initial: .object(forecastData(week: weekIso)))
                ctx.registerCall(dataVar: "holidays", statusVar: "hStatus", errorVar: "hErr", loadingVar: "hLoad", progressVar: nil, initial: .array(holidaysFor(year: yr, country: "US").map { .object($0) }))
                ctx.registerCall(dataVar: "extHolidays", statusVar: "ehStatus", errorVar: "ehErr", loadingVar: "ehLoad", progressVar: nil, initial: .array([]))

                _ = ctx.state("deptFilter", initial: .string(dept))
                _ = ctx.state("search", initial: .string(q))
                _ = ctx.state("activeView", initial: .string(view))
                _ = ctx.state("country", initial: .string("US"))
                _ = ctx.state("autoLoading", initial: .bool(false))
                _ = ctx.state("autoJobId", initial: .int(0))
                _ = ctx.state("modalOpen", initial: .bool(false))
                _ = ctx.state("modalZ", initial: .int(Int64(ZIndex.layer("modal"))))
                _ = ctx.state("mId", initial: .int(0))
                _ = ctx.state("mEmpId", initial: .string("0"))
                _ = ctx.state("mDeptId", initial: .string("1"))
                _ = ctx.state("mDate", initial: .string(weekIso))
                _ = ctx.state("mStart", initial: .string("07:00"))
                _ = ctx.state("mEnd", initial: .string("15:30"))
                _ = ctx.state("mBreak", initial: .string("30"))
                _ = ctx.state("mType", initial: .string("morning"))
                _ = ctx.state("mStatus", initial: .string("draft"))
                _ = ctx.state("mNotes", initial: .string(""))
                _ = ctx.state("mErr", initial: .string(""))
                _ = ctx.state("compliance", initial: .object(["hard": .array([]), "warnings": .array([]), "hours": .double(8.0)]))
                ctx.setProp("isManager", .bool(Auth.can("manage_roster", user: u)))
                return "<div data-pe-e=\"0\">\(ctx.reactiveBlock(0, "<div class=\"page\"><header class=\"page-head\"><h1>\(Html.escape(roster["weekLabel"]?.stringValue ?? "Weekly Roster"))</h1></header></div>"))</div>"
            },
            minifiedJs: js,
            isInteractive: true,
            sourceFile: "ui/pages/index.lyns"
        ))
    }

    // MARK: - 3. Requests (`/requests`)

    private static func registerRequestsPage() {
        let js = """
        window.__lyn&&window.__lyn.register("RosterRequests",{
          context:{toast:"toast"},
          live:true,
          blocks:{
            0:(s,p)=>{
              const h=__pe.h;
              const d=s.data||{swaps:[],timeOff:[],myShifts:[],employees:[],pendingCount:0};
              const isMgr=!!p.isManager;
              const tab=s.activeTab||"pending";
              const swaps=(d.swaps||[]).filter(x=>tab==="all"||tab==="swaps"||(tab==="pending"&&x.status==="pending"));
              const ptos=(d.timeOff||[]).filter(x=>tab==="all"||tab==="timeoff"||(tab==="pending"&&x.status==="pending"));
              const refresh=async(s)=>{s.data=await window.__lyn.callServer("list_requests",[]);};
              return h("div",{class:"page"},
                h("header",{class:"page-head"},
                  h("div",null,h("h1",null,"Swaps & Time Off"),h("p",{class:"muted"},"Review pending shift swaps, PTO requests, or submit a new request.")),
                  h("div",{class:"seg"},
                    ...[["pending","Pending ("+String(d.pendingCount||0)+")"],["swaps","Swaps"],["timeoff","Time Off"],["all","All"]].map(([k,lbl])=>
                      h("button",{type:"button",class:"seg-btn"+(tab===k?" active":""),onClick:(s,p,_ev)=>{s.activeTab=k;window.__lyn.navigate("/requests?tab="+k,{shallow:true});}},lbl)
                    )
                  )
                ),
                h("div",{class:"two-col"},
                  h("section",{class:"panel"},
                    h("h2",null,"Shift Swap Requests"),
                    h("div",{class:"req-list"},
                      swaps.length===0?h("p",{class:"muted small"},"No matching swap requests."):
                      swaps.map(sr=>h("div",{class:"req-card"},
                        h("div",{class:"row-between"},
                          h("div",{class:"row-gap"},h("span",{class:"dot",style:{background:sr.dept_color||"#6366f1"}}),h("strong",null,sr.requester_name+" → "+sr.target_name)),
                          h("span",{class:"pill pill-"+sr.status},String(sr.status||"").toUpperCase())
                        ),
                        h("div",{class:"small muted"},sr.dept_code+" · "+sr.work_date+" "+sr.start_time+"–"+sr.end_time),
                        h("p",{class:"req-reason"},sr.reason),
                        (sr.status==="pending"&&isMgr)?h("div",{class:"row-gap"},
                          h("button",{type:"button",class:"btn btn-primary btn-sm",onClick:async(s,p,_ev)=>{try{await window.__lyn.callServer("review_swap",[Number(sr.id),"approved"]);await refresh(s);s.toast="Approved swap & reassigned shift";}catch(e){s.toast="⚠ "+(e.message||"Conflict");}}},"Approve & Reassign"),
                          h("button",{type:"button",class:"btn btn-ghost btn-sm",onClick:async(s,p,_ev)=>{await window.__lyn.callServer("review_swap",[Number(sr.id),"rejected"]);await refresh(s);s.toast="Rejected swap request";}},"Reject")
                        ):(sr.reviewed_by?h("div",{class:"small muted"},"Reviewed by "+sr.reviewed_by):null)
                      ))
                    )
                  ),
                  h("section",{class:"panel"},
                    h("h2",null,"Time-Off Requests"),
                    h("div",{class:"req-list"},
                      ptos.length===0?h("p",{class:"muted small"},"No matching time-off requests."):
                      ptos.map(to=>h("div",{class:"req-card"},
                        h("div",{class:"row-between"},
                          h("strong",null,to.employee_name+" · "+String(to.type||"").toUpperCase()),
                          h("span",{class:"pill pill-"+to.status},String(to.status||"").toUpperCase())
                        ),
                        h("div",{class:"small muted"},to.dept_code+" · "+to.start_date+" → "+to.end_date),
                        h("p",{class:"req-reason"},to.reason),
                        (to.status==="pending"&&isMgr)?h("div",{class:"row-gap"},
                          h("button",{type:"button",class:"btn btn-primary btn-sm",onClick:async(s,p,_ev)=>{await window.__lyn.callServer("review_time_off",[Number(to.id),"approved"]);await refresh(s);s.toast="Approved time-off";}},"Approve"),
                          h("button",{type:"button",class:"btn btn-ghost btn-sm",onClick:async(s,p,_ev)=>{await window.__lyn.callServer("review_time_off",[Number(to.id),"rejected"]);await refresh(s);s.toast="Rejected time-off";}},"Reject")
                        ):(to.reviewed_by?h("div",{class:"small muted"},"Reviewed by "+to.reviewed_by):null)
                      ))
                    )
                  )
                ),
                h("div",{class:"two-col",style:{"margin-top":"16px"}},
                  h("section",{class:"panel"},
                    h("h2",null,"Request a Shift Swap"),
                    h("form",{class:"stack",onSubmit:async(s,p,e)=>{
                      e.preventDefault();
                      try{
                        await window.__lyn.callServer("create_swap_request",[Number(s.swapShiftId||0),Number(s.swapTargetId||0),s.swapReason||""]);
                        s.swapReason="";await refresh(s);s.toast="Submitted shift swap request";
                      }catch(err){s.toast="⚠ "+(err.message||"Failed");}
                    }},
                      h("label",{class:"field"},h("span",null,"Your Upcoming Shift"),h("select",{value:s.swapShiftId,onChange:(s,p,e)=>{s.swapShiftId=e.target.value;}},...(d.myShifts||[]).map(ms=>h("option",{value:String(ms.id)},ms.dept_code+" · "+ms.work_date+" "+ms.start_time+"–"+ms.end_time)))),
                      h("label",{class:"field"},h("span",null,"Proposed Replacement"),h("select",{value:s.swapTargetId,onChange:(s,p,e)=>{s.swapTargetId=e.target.value;}},h("option",{value:"0"},"Open Swap Pool"),...(d.employees||[]).map(em=>h("option",{value:String(em.id)},em.name)))),
                      h("label",{class:"field"},h("span",null,"Reason"),h("input",{value:s.swapReason||"",placeholder:"e.g. Evening seminar",onInput:(s,p,e)=>{s.swapReason=e.target.value;}})),
                      h("button",{type:"submit",class:"btn btn-primary"},"Submit Swap Request")
                    )
                  ),
                  h("section",{class:"panel"},
                    h("h2",null,"Request Time Off"),
                    h("form",{class:"stack",onSubmit:async(s,p,e)=>{
                      e.preventDefault();
                      try{
                        await window.__lyn.callServer("create_time_off",[s.ptoStart,s.ptoEnd,s.ptoType,s.ptoReason||""]);
                        s.ptoReason="";await refresh(s);s.toast="Submitted time-off request";
                      }catch(err){s.toast="⚠ "+(err.message||"Failed");}
                    }},
                      h("div",{class:"form-grid"},
                        h("label",{class:"field"},h("span",null,"Start Date"),h("input",{type:"date",value:s.ptoStart,onChange:(s,p,e)=>{s.ptoStart=e.target.value;}})),
                        h("label",{class:"field"},h("span",null,"End Date"),h("input",{type:"date",value:s.ptoEnd,onChange:(s,p,e)=>{s.ptoEnd=e.target.value;}}))
                      ),
                      h("label",{class:"field"},h("span",null,"Leave Type"),h("select",{value:s.ptoType,onChange:(s,p,e)=>{s.ptoType=e.target.value;}},h("option",{value:"pto"},"PTO"),h("option",{value:"sick"},"Sick"),h("option",{value:"unpaid"},"Unpaid"))),
                      h("label",{class:"field"},h("span",null,"Reason"),h("input",{value:s.ptoReason||"",placeholder:"e.g. Family travel",onInput:(s,p,e)=>{s.ptoReason=e.target.value;}})),
                      h("button",{type:"submit",class:"btn btn-primary"},"Submit Time-Off Request")
                    )
                  )
                )
              );
            }
          }
        });
        """
        ComponentRegistry.register(ComponentRegistry.Entry(
            name: "RosterRequests",
            renderer: { props, ctx in
                guard let u = currentPersona() else { try Page.redirect("/login") }
                let data = listRequests()
                let firstShift = (data["myShifts"]?.arrayValue?.first?["id"]?.coercedString) ?? "0"
                Page.title("Swaps & Time Off — ShiftGrid")
                _ = ctx.live("data", channel: "swap_requests", initial: .object(data), rpc: "list_requests")
                _ = try ctx.context("toast", key: "toast", defaultValue: .string(""))
                _ = ctx.state("activeTab", initial: .string(props["tab"]?.stringValue ?? "pending"))
                _ = ctx.state("swapShiftId", initial: .string(firstShift))
                _ = ctx.state("swapTargetId", initial: .string("0"))
                _ = ctx.state("swapReason", initial: .string(""))
                _ = ctx.state("ptoStart", initial: .string(DemoBootstrap.dateAddingDays(days: 3)))
                _ = ctx.state("ptoEnd", initial: .string(DemoBootstrap.dateAddingDays(days: 4)))
                _ = ctx.state("ptoType", initial: .string("pto"))
                _ = ctx.state("ptoReason", initial: .string(""))
                ctx.setProp("isManager", .bool(Auth.can("manage_roster", user: u)))
                return "<div>\(ctx.reactiveBlock(0, "<div class=\"page\"><header class=\"page-head\"><h1>Swaps &amp; Time Off</h1></header></div>"))</div>"
            },
            minifiedJs: js,
            isInteractive: true,
            sourceFile: "ui/pages/requests.lyns"
        ))
    }

    // MARK: - 4. Staff (`/staff`)

    private static func registerStaffPage() {
        let js = """
        window.__lyn&&window.__lyn.register("RosterStaff",{
          context:{toast:"toast"},
          live:true,
          blocks:{
            0:(s,p)=>{
              const h=__pe.h;
              const dir=s.dir||{departments:[],employees:[],weekLabel:""};
              const isMgr=!!p.isManager;
              const refresh=async(s)=>{s.dir=await window.__lyn.callServer("list_staff_directory",[]);};
              const openEmp=(s,e)=>{
                s.eId=Number((e&&e.id)||0);s.eName=(e&&e.name)||"";s.eEmail=(e&&e.email)||"";
                s.eDeptId=String((e&&e.department_id)||(dir.departments[0]&&dir.departments[0].id)||1);
                s.eRole=(e&&e.role)||"staff";s.eTitle=(e&&e.title)||"";s.eRate=String((e&&e.hourly_rate)??32);
                s.eMaxH=String((e&&e.max_hours_week)??40);s.eSkills=(e&&e.skills)||"";s.eErr="";
                s.modalZ=__pe.swift.z_index_next("modal");s.modalOpen=true;
              };
              const closeEmp=(s)=>{__pe.swift.z_index_release("modal",s.modalZ);s.modalOpen=false;};
              const list=(dir.employees||[]).filter(e=>{
                if(s.deptFilter!=="ALL"&&e.dept_code!==s.deptFilter) return false;
                if(s.search){const q=s.search.toLowerCase();if(!((e.name||"")+" "+(e.title||"")+" "+(e.skills||"")).toLowerCase().includes(q)) return false;}
                return true;
              });
              return h("div",{class:"page"},
                h("header",{class:"page-head"},
                  h("div",null,h("h1",null,"Staff & Departments"),h("p",{class:"muted"},"Week of "+(dir.weekLabel||"")+" · "+list.length+" staff shown")),
                  h("div",{class:"head-actions"},
                    s.deptFilter!=="ALL"?h("button",{type:"button",class:"btn btn-ghost btn-sm",onClick:(s,p,_ev)=>{s.deptFilter="ALL";window.__lyn.navigate("/staff",{shallow:true});}},"Clear "+s.deptFilter+" Filter"):null,
                    isMgr?h("button",{type:"button",class:"btn btn-primary btn-sm",onClick:(s,p,_ev)=>openEmp(s,null)},"+ Add Employee"):null
                  )
                ),
                h("section",{class:"dept-cards"},
                  ...(dir.departments||[]).map(d=>h("button",{type:"button",class:"dept-card"+(s.deptFilter===d.code?" active":""),onClick:(s,p,_ev)=>{const next=s.deptFilter===d.code?"ALL":d.code;s.deptFilter=next;window.__lyn.navigate(next==="ALL"?"/staff":"/staff?dept="+next,{shallow:true});}},
                    h("div",{class:"row-between"},h("div",{class:"row-gap"},h("span",{class:"dot",style:{background:d.color}}),h("strong",null,d.name)),h("span",{class:"pill pill-subtle"},d.code)),
                    h("div",{class:"small muted"},"Min "+String(d.min_daily_staff)+"/day · Budget $"+Number(d.weekly_budget||0).toLocaleString()+"/wk")
                  ))
                ),
                h("div",{class:"toolbar"},h("input",{type:"search",class:"search-input",placeholder:"Search staff by name, title, or skill...",value:s.search||"",onInput:(s,p,e)=>{s.search=e.target.value;}})),
                h("section",{class:"staff-grid"},
                  ...list.map(e=>h("div",{class:"staff-card panel"+(!e.active?" inactive":"")},
                    h("div",{class:"row-between"},
                      h("div",{class:"row-gap"},
                        h("span",{class:"avatar",style:{background:e.dept_color||"#6366f1"}},String(e.name||"U").split(" ").map(x=>x[0]).join("").slice(0,2).toUpperCase()),
                        h("div",null,h("strong",null,e.name),h("div",{class:"small muted"},e.title+" · "+e.dept_code))
                      ),
                      h("span",{class:"pill "+(!e.active?"pill-danger":"pill-subtle")},!e.active?"INACTIVE":String(e.role||"").toUpperCase())
                    ),
                    h("div",{class:"staff-stats"},
                      h("div",null,h("div",{class:"small muted"},"Rate"),h("strong",null,"$"+String(e.hourly_rate)+"/h")),
                      h("div",null,h("div",{class:"small muted"},"Cap"),h("strong",null,String(e.max_hours_week)+"h/wk")),
                      h("div",null,h("div",{class:"small muted"},"Scheduled"),h("strong",null,String(e.week_hours)+"h ("+String(e.util_pct)+"%)"))
                    ),
                    h("div",{class:"progress-track"},h("div",{class:"progress-fill"+(Number(e.util_pct)>100?" fill-danger":""),style:{width:String(Math.min(100,Number(e.util_pct||0)))+"%"}})),
                    h("div",{class:"skill-row"},...(e.skill_list||[]).map(sk=>h("span",{class:"pill pill-subtle"},sk))),
                    isMgr?h("div",{class:"row-gap",style:{"margin-top":"10px"}},
                      h("button",{type:"button",class:"btn btn-ghost btn-sm",onClick:(s,p,_ev)=>openEmp(s,e)},"Edit Profile"),
                      h("button",{type:"button",class:"btn btn-ghost btn-sm",onClick:async(s,p,_ev)=>{await window.__lyn.callServer("toggle_employee_active",[Number(e.id)]);await refresh(s);s.toast="Updated "+e.name;}},e.active?"Deactivate":"Reactivate")
                    ):null
                  ))
                ),
                s.modalOpen?h("div",{class:"modal-backdrop",style:{"z-index":String(s.modalZ)},onClick:(s,p,e)=>{if(e.target===e.currentTarget) closeEmp(s);}},
                  h("div",{class:"modal-card"},
                    h("div",{class:"modal-head"},h("h2",null,Number(s.eId)>0?"Edit Employee":"Add Employee"),h("button",{type:"button",class:"btn btn-ghost btn-sm",onClick:closeEmp},"×")),
                    s.eErr?h("div",{class:"alert alert-danger"},s.eErr):null,
                    h("form",{class:"stack",onSubmit:async(s,p,e)=>{
                      e.preventDefault();s.eErr="";
                      try{
                        await window.__lyn.callServer("save_employee",[Number(s.eId||0),s.eName,s.eEmail,Number(s.eDeptId||1),s.eRole,s.eTitle,Number(s.eRate||28),Number(s.eMaxH||40),s.eSkills||""]);
                        closeEmp(s);await refresh(s);s.toast="Saved employee profile";
                      }catch(err){s.eErr=err.message||"Failed";}
                    }},
                      h("div",{class:"form-grid"},
                        h("label",{class:"field"},h("span",null,"Full Name"),h("input",{value:s.eName,onInput:(s,p,e)=>{s.eName=e.target.value;}})),
                        h("label",{class:"field"},h("span",null,"Work Email"),h("input",{type:"email",value:s.eEmail,onInput:(s,p,e)=>{s.eEmail=e.target.value;}})),
                        h("label",{class:"field"},h("span",null,"Department"),h("select",{value:s.eDeptId,onChange:(s,p,e)=>{s.eDeptId=e.target.value;}},...(dir.departments||[]).map(d=>h("option",{value:String(d.id)},d.code+" — "+d.name)))),
                        h("label",{class:"field"},h("span",null,"Role"),h("select",{value:s.eRole,onChange:(s,p,e)=>{s.eRole=e.target.value;}},h("option",{value:"staff"},"staff"),h("option",{value:"lead"},"lead"),h("option",{value:"manager"},"manager"))),
                        h("label",{class:"field"},h("span",null,"Job Title"),h("input",{value:s.eTitle,onInput:(s,p,e)=>{s.eTitle=e.target.value;}})),
                        h("label",{class:"field"},h("span",null,"Hourly Rate ($)"),h("input",{type:"number",step:"0.5",min:"10",value:s.eRate,onInput:(s,p,e)=>{s.eRate=e.target.value;}})),
                        h("label",{class:"field"},h("span",null,"Max Hours/Week"),h("input",{type:"number",min:"8",max:"72",value:s.eMaxH,onInput:(s,p,e)=>{s.eMaxH=e.target.value;}})),
                        h("label",{class:"field"},h("span",null,"Skills (comma-separated)"),h("input",{value:s.eSkills,onInput:(s,p,e)=>{s.eSkills=e.target.value;}}))
                      ),
                      h("div",{class:"modal-foot"},h("span",null,""),h("div",{class:"row-gap"},h("button",{type:"button",class:"btn btn-ghost",onClick:closeEmp},"Cancel"),h("button",{type:"submit",class:"btn btn-primary"},"Save Profile")))
                    )
                  )
                ):null
              );
            }
          }
        });
        """
        ComponentRegistry.register(ComponentRegistry.Entry(
            name: "RosterStaff",
            renderer: { props, ctx in
                guard let u = currentPersona() else { try Page.redirect("/login") }
                let dir = listStaffDirectory()
                Page.title("Staff & Departments — ShiftGrid")
                _ = ctx.live("dir", channel: "employees", initial: .object(dir), rpc: "list_staff_directory")
                _ = try ctx.context("toast", key: "toast", defaultValue: .string(""))
                _ = ctx.state("deptFilter", initial: .string(props["dept"]?.stringValue ?? "ALL"))
                _ = ctx.state("search", initial: .string(props["q"]?.stringValue ?? ""))
                _ = ctx.state("modalOpen", initial: .bool(false))
                _ = ctx.state("modalZ", initial: .int(Int64(ZIndex.layer("modal"))))
                _ = ctx.state("eId", initial: .int(0)); _ = ctx.state("eName", initial: .string("")); _ = ctx.state("eEmail", initial: .string(""))
                _ = ctx.state("eDeptId", initial: .string("1")); _ = ctx.state("eRole", initial: .string("staff")); _ = ctx.state("eTitle", initial: .string(""))
                _ = ctx.state("eRate", initial: .string("32")); _ = ctx.state("eMaxH", initial: .string("40")); _ = ctx.state("eSkills", initial: .string("")); _ = ctx.state("eErr", initial: .string(""))
                ctx.setProp("isManager", .bool(Auth.can("manage_roster", user: u)))
                return "<div>\(ctx.reactiveBlock(0, "<div class=\"page\"><header class=\"page-head\"><h1>Staff &amp; Departments</h1></header></div>"))</div>"
            },
            minifiedJs: js,
            isInteractive: true,
            sourceFile: "ui/pages/staff.lyns"
        ))
    }

    // MARK: - 5. Analytics (`/analytics`)

    private static func registerAnalyticsPage() {
        let js = """
        window.__lyn&&window.__lyn.register("RosterAnalytics",{
          context:{toast:"toast"},
          live:true,
          blocks:{
            0:(s,p)=>{
              const h=__pe.h;
              const d=s.data||{summary:{},departments:[],overtimeList:[],audit:[],jobs:[]};
              const sum=d.summary||{};
              const isMgr=!!p.isManager;
              return h("div",{class:"page"},
                h("header",{class:"page-head"},
                  h("div",{class:"week-nav"},
                    h("a",{class:"btn btn-ghost btn-sm",href:"/analytics?week="+encodeURIComponent(d.prevWeek||"")},"← Prev"),
                    h("h1",null,"Budget & Payroll · "+(d.weekLabel||"")),
                    h("a",{class:"btn btn-ghost btn-sm",href:"/analytics?week="+encodeURIComponent(d.nextWeek||"")},"Next →")
                  ),
                  isMgr?h("button",{type:"button",class:"btn btn-primary",disabled:s.expLoading,onClick:async(s,p,_ev)=>{
                    s.expLoading=true;
                    try{
                      const r=await window.__lyn.callServer("dispatch_payroll_export",[d.week]);
                      await window.__lyn.callServer("process_queued_jobs",[3]);
                      s.expJobId=Number(r.jobId||0);
                      s.data=await window.__lyn.callServer("get_analytics",[d.week]);
                      s.toast="Payroll CSV export ready (Job #"+s.expJobId+")";
                    }finally{s.expLoading=false;}
                  }},s.expLoading?"Exporting...":"⤓ Export Payroll CSV (Queue Job)"):null
                ),
                Number(s.expJobId)>0?h("div",{class:"alert alert-ok row-between"},
                  h("span",null,"Payroll export Job #"+s.expJobId+" completed."),
                  h("div",{class:"row-gap"},
                    h("a",{class:"btn btn-primary btn-sm",href:"/api/payroll/"+s.expJobId+"/download","data-reload":""},"⤓ Download CSV"),
                    h("a",{class:"btn btn-ghost btn-sm",href:"/jobs/"+s.expJobId},"View Job Monitor →")
                  )
                ):null,
                h("section",{class:"kpi-strip"},
                  h("div",{class:"kpi-card"},h("div",{class:"kpi-label"},"Total Weekly Payroll"),h("div",{class:"kpi-val"},"$"+Number(sum.cost||0).toLocaleString())),
                  h("div",{class:"kpi-card"},h("div",{class:"kpi-label"},"Scheduled Hours"),h("div",{class:"kpi-val"},String(sum.hours||0)+"h")),
                  h("div",{class:"kpi-card"},h("div",{class:"kpi-label"},"Overtime Exposure"),h("div",{class:"kpi-val text-danger"},String(sum.overtime||0)+"h")),
                  h("div",{class:"kpi-card"},h("div",{class:"kpi-label"},"Unfilled Shifts"),h("div",{class:"kpi-val text-warn"},String(sum.open||0)))
                ),
                h("div",{class:"two-col"},
                  h("section",{class:"panel"},
                    h("h2",null,"Department Budget Utilization"),
                    ...(d.departments||[]).map(dep=>h("div",{class:"budget-row"},
                      h("div",{class:"row-between"},h("strong",null,dep.code+" · "+dep.name),h("span",{class:"small muted"},String(dep.hours)+"h · $"+Number(dep.cost||0).toLocaleString()+" / $"+Number(dep.budget||0).toLocaleString()+" ("+String(dep.pct)+"%)")),
                      h("div",{class:"progress-track"},h("div",{class:"progress-fill"+(Number(dep.pct)>100?" fill-danger":(Number(dep.pct)>=86?" fill-warn":"")),style:{width:String(Math.min(100,Number(dep.pct||0)))+"%"}}))
                    ))
                  ),
                  h("section",{class:"panel"},
                    h("h2",null,"Overtime Compliance Watchlist"),
                    (d.overtimeList||[]).length===0?h("p",{class:"muted small"},"No employees exceed weekly cap."):
                    h("table",{class:"simple-table"},
                      h("thead",null,h("tr",null,h("th",null,"Employee"),h("th",null,"Dept"),h("th",null,"Hrs/Cap"),h("th",null,"OT"),h("th",null,"Cost"))),
                      h("tbody",null,...(d.overtimeList||[]).map(o=>h("tr",null,h("td",null,o.name),h("td",null,o.dept_code),h("td",null,o.hours+"/"+o.cap+"h"),h("td",null,h("span",{class:"pill pill-danger"},"+"+o.overtime+"h")),h("td",null,"$"+Number(o.cost||0).toLocaleString()))))
                    )
                  )
                ),
                h("div",{class:"two-col",style:{"margin-top":"16px"}},
                  h("section",{class:"panel"},
                    h("h2",null,"Recent Durable Queue Jobs"),
                    (d.jobs||[]).length===0?h("p",{class:"muted small"},"No queue jobs yet."):
                    h("div",{class:"audit-list"},...(d.jobs||[]).map(j=>h("div",{class:"audit-row"},h("div",null,h("strong",null,"#"+j.job_id)," · ",j.message||j.status),h("a",{class:"btn btn-ghost btn-sm",href:"/jobs/"+j.job_id},"Open"))))
                  ),
                  h("section",{class:"panel"},
                    h("h2",null,"Live Audit Trail"),
                    h("div",{class:"audit-list"},...(d.audit||[]).map(a=>h("div",{class:"audit-row"},h("div",null,h("strong",null,a.actor)," ",a.summary),h("span",{class:"small muted"},a.time))))
                  )
                )
              );
            }
          }
        });
        """
        ComponentRegistry.register(ComponentRegistry.Entry(
            name: "RosterAnalytics",
            renderer: { props, ctx in
                guard let u = currentPersona() else { try Page.redirect("/login") }
                let w = props["week"]?.stringValue ?? ""
                let data = getAnalytics(week: w)
                Page.title("Budget & Payroll — ShiftGrid")
                _ = ctx.live("data", channel: "shifts", initial: .object(data), rpc: "get_analytics", args: [.string(data["week"]?.stringValue ?? "")])
                _ = try ctx.context("toast", key: "toast", defaultValue: .string(""))
                _ = ctx.state("expLoading", initial: .bool(false))
                _ = ctx.state("expJobId", initial: .int(0))
                ctx.setProp("isManager", .bool(Auth.can("manage_roster", user: u)))
                return "<div>\(ctx.reactiveBlock(0, "<div class=\"page\"><header class=\"page-head\"><h1>Budget &amp; Payroll</h1></header></div>"))</div>"
            },
            minifiedJs: js,
            isInteractive: true,
            sourceFile: "ui/pages/analytics.lyns"
        ))
    }

    // MARK: - 6. Jobs, 7. Login, 8. NotFound

    private static func registerJobsPage() {
        let js = """
        window.__lyn&&window.__lyn.register("RosterJobs",{
          live:true,
          blocks:{
            0:(s,p)=>{
              const h=__pe.h;
              const j=s.job||{status:"queued",progress:0,message:"Waiting for worker..."};
              const st=j.status||"queued";const pct=Number(j.progress||0);const res=j.result||{};
              return h("div",{class:"page"},
                h("header",{class:"page-head"},
                  h("h1",null,"Job #"+p.jobId+" — ShiftGrid"),
                  h("div",{class:"head-actions"},
                    h("button",{type:"button",class:"btn btn-primary btn-sm",onClick:async(s,p,_ev)=>{await window.__lyn.callServer("process_queued_jobs",[3]);s.job=await window.__lyn.callServer("job_progress",[Number(p.jobId)]);}},"↻ Run Queue Worker"),
                    h("a",{class:"btn btn-ghost btn-sm",href:"/"},"← Back to Roster"),
                    h("a",{class:"btn btn-ghost btn-sm",href:"/analytics"},"Budget & Payroll")
                  )
                ),
                h("div",{class:"job-card panel"},
                  h("div",{class:"job-head"},h("strong",null,"ShiftGrid Job #"+p.jobId),h("span",{class:"pill pill-"+st},st.toUpperCase()+" · "+pct+"%")),
                  h("div",{class:"progress-track",style:{margin:"12px 0"}},h("div",{class:"progress-fill",style:{width:pct+"%"}})),
                  h("p",{class:"job-msg"},j.message||""),
                  j.error?h("div",{class:"alert alert-danger"},j.error):null,
                  res.downloadUrl?h("a",{class:"btn btn-primary btn-sm",href:res.downloadUrl,"data-reload":""},"⤓ Download Payroll CSV"):null,
                  (Array.isArray(res.details)&&res.details.length>0)?h("ul",{class:"job-details"},...res.details.map(line=>h("li",null,line))):null
                )
              );
            }
          }
        });
        """
        ComponentRegistry.register(ComponentRegistry.Entry(
            name: "RosterJobs",
            renderer: { props, ctx in
                let jid = props["jobId"]?.intValue ?? 0
                guard ownsJob(jid) else { try Page.notFound() }
                _ = try? Queue.work(queue: "default", maxJobs: 3)
                var snap = Queue.jobProgress(Int64(jid)) ?? ["job_id": .int(Int64(jid)), "status": .string("queued"), "progress": .int(0), "message": .string("Waiting for worker...")]
                if let rs = snap["result"]?.stringValue, let parsed = try? LynValue.parseJSON(rs) { snap["result"] = parsed }
                Page.title("Job #\(jid) — ShiftGrid")
                ctx.setProp("jobId", .int(Int64(jid)))
                _ = ctx.live("job", channel: "job:\(jid)", initial: .object(snap), rpc: "job_progress", args: [.int(Int64(jid))])
                return "<div>\(ctx.reactiveBlock(0, "<div class=\"page\"><h1>Job #\(jid) — ShiftGrid</h1></div>"))</div>"
            },
            minifiedJs: js,
            isInteractive: true,
            sourceFile: "ui/pages/jobs.lyns"
        ))
    }

    private static func registerLoginPage() {
        let js = """
        window.__lyn&&window.__lyn.register("RosterLogin",{
          blocks:{
            0:(s,p)=>{
              const h=__pe.h;
              const accs=(p.accounts||[]).slice(0,4);
              return h("div",{class:"login-card panel"},
                h("div",{class:"brand",style:{"margin-bottom":"16px"}},h("div",{class:"brand-mark"},"SG"),h("div",null,h("div",{class:"brand-name"},"ShiftGrid"),h("div",{class:"brand-sub"},"Hospital Shift Roster & Scheduling"))),
                s.error?h("div",{class:"alert alert-danger"},s.error):null,
                h("form",{class:"stack",onSubmit:async(s,p,e)=>{
                  e.preventDefault();s.busy=true;s.error="";
                  try{await window.__lyn.callServer("sign_in_employee",[s.email,s.password]);window.__lyn.navigate("/",{reload:true});}
                  catch(err){s.error=err.message||"Sign in failed";}finally{s.busy=false;}
                }},
                  h("label",{class:"field"},h("span",null,"Email"),h("input",{type:"email",value:s.email,onInput:(s,p,e)=>{s.email=e.target.value;}})),
                  h("label",{class:"field"},h("span",null,"Password"),h("input",{type:"password",value:s.password,onInput:(s,p,e)=>{s.password=e.target.value;}})),
                  h("button",{type:"submit",class:"btn btn-primary btn-block",disabled:s.busy},s.busy?"Signing in...":"Sign In")
                ),
                h("hr",{class:"divider"}),
                h("p",{class:"small muted"},"1-Click Demo Personas (password: demo1234):"),
                h("div",{class:"demo-grid"},
                  ...accs.map(a=>h("button",{type:"button",class:"demo-btn",onClick:async(s,p,_ev)=>{await window.__lyn.callServer("switch_persona",[Number(a.id)]);window.__lyn.navigate("/",{reload:true});}},
                    h("strong",null,a.name),h("span",{class:"small muted"},String(a.role||"").toUpperCase()+" · "+a.title)
                  ))
                )
              );
            }
          }
        });
        """
        ComponentRegistry.register(ComponentRegistry.Entry(
            name: "RosterLogin",
            renderer: { _, ctx in
                Page.title("Sign In — ShiftGrid")
                _ = ctx.state("email", initial: .string("elena@shiftgrid.io"))
                _ = ctx.state("password", initial: .string("demo1234"))
                _ = ctx.state("error", initial: .string(""))
                _ = ctx.state("busy", initial: .bool(false))
                ctx.setProp("accounts", .array(demoAccounts().map { .object($0) }))
                return "<div>\(ctx.reactiveBlock(0, "<div class=\"login-card panel\"><h1>Sign In — ShiftGrid</h1></div>"))</div>"
            },
            minifiedJs: js,
            isInteractive: true,
            sourceFile: "ui/pages/login.lyns"
        ))
    }

    private static func registerNotFoundPage() {
        ComponentRegistry.register(ComponentRegistry.Entry(
            name: "RosterNotFound",
            renderer: { _, _ in
                Page.title("Not Found — ShiftGrid")
                return """
                <div class="empty-page">
                  <h1>404 · Page Not Found</h1>
                  <p class="muted">No ShiftGrid route matches <code>\(Html.escape(Page.path()))</code>.</p>
                  <a class="btn btn-primary" href="/">Return to Weekly Roster</a>
                </div>
                """
            },
            minifiedJs: "",
            isInteractive: false,
            sourceFile: "ui/pages/not_found.lyns"
        ))
    }
}
