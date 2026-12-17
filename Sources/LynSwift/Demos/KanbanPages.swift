import Foundation

extension KanbanDemo {
    static let darkCssHead = "<style>:root{--bg:#0b1120;--surface:#111827;--surface-2:#1e293b;--surface-3:#243247;--border:#26344d;--text:#f1f5f9;--muted:#94a3b8;--accent:#818cf8;--accent-soft:rgba(129,140,248,.16);--shadow:0 12px 32px rgba(0,0,0,.48)}</style>"

    static func registerPages(routes: RouteTable) {
        routes.setRootLayout("KanbanLayout")
        routes.setNotFound("KanbanNotFound")

        registerLayout()
        registerIndexPage()
        registerSprintsPage()
        registerTeamPage()
        registerInsightsPage()
        registerJobsPage()
        registerLoginPage()
        registerNotFoundPage()

        routes.addPage(PageRoute(pattern: "/", componentName: "KanbanIndex", layouts: ["KanbanLayout"], sourceFile: "ui/pages/index.lyns"))
        routes.addPage(PageRoute(pattern: "/sprints", componentName: "KanbanSprints", layouts: ["KanbanLayout"], sourceFile: "ui/pages/sprints.lyns"))
        routes.addPage(PageRoute(pattern: "/team", componentName: "KanbanTeam", layouts: ["KanbanLayout"], sourceFile: "ui/pages/team.lyns"))
        routes.addPage(PageRoute(pattern: "/insights", componentName: "KanbanInsights", layouts: ["KanbanLayout"], sourceFile: "ui/pages/insights.lyns"))
        routes.addPage(PageRoute(pattern: "/jobs/{jobId}", componentName: "KanbanJobs", layouts: ["KanbanLayout"], sourceFile: "ui/pages/jobs.lyns", paramTypes: ["jobId": .int]))
        routes.addPage(PageRoute(pattern: "/login", componentName: "KanbanLogin", layouts: ["KanbanLayout"], sourceFile: "ui/pages/login.lyns"))
    }

    // MARK: - 1. Layout Shell

    private static func registerLayout() {
        let js = """
        window.__lyn&&window.__lyn.register("KanbanLayout",{
          context:{theme:"theme",toast:"toast"},
          nav:true,
          live:true,
          page:[
            {kind:"head",fn:(s)=>s.theme==="dark"?'<meta name="theme-color" content="#0b1120">'+`\(darkCssHead)`:'<meta name="theme-color" content="#f4f6fb">'}
          ],
          blocks:{
            0:(s,p)=>{
              const h=__pe.h;
              const path=location.pathname;
              if(path==="/login") return null;
              const u=p.user;
              const accounts=p.accounts||[];
              const projects=s.projects||[];
              const curProj=(new URLSearchParams(location.search).get("project")||"SFL").toUpperCase();
              const navItems=[
                {href:"/",ic:"▦",label:"Kanban Board"},
                {href:"/sprints",ic:"⟳",label:"Sprints & Backlog"},
                {href:"/team",ic:"◎",label:"Team & Digest"},
                {href:"/insights",ic:"◩",label:"Insights & Cron"}
              ];
              return h("aside",{class:"sidebar"},
                h("div",{class:"brand"},
                  h("div",{class:"brand-mark"},"SF"),
                  h("div",null,
                    h("div",{class:"brand-name"},"SprintFlow"),
                    h("div",{class:"brand-sub"},"Zero-JS Lyn Kanban")
                  )
                ),
                h("div",{class:"nav-section"},"Workspace"),
                h("nav",{class:"nav-list"},
                  ...navItems.map(it=>h("a",{class:"nav-item"+(path===it.href?" active":""),href:it.href},
                    h("span",{class:"nav-ic"},it.ic),it.label
                  ))
                ),
                h("div",{class:"nav-section"},"Projects"),
                h("div",{class:"proj-list"},
                  ...projects.map(pr=>h("a",{class:"proj-item"+(curProj===String(pr.code||"").toUpperCase()&&path==="/"?" active":""),href:"/?project="+encodeURIComponent(pr.code||"SFL")},
                    h("span",{class:"dot",style:{background:pr.color||"#6366f1"}}),
                    h("span",{class:"proj-name"},pr.name||pr.code),
                    h("span",{class:"proj-badge"},String(pr.open_count||0))
                  ))
                ),
                h("div",{class:"sidebar-spacer"}),
                h("div",{class:"sidebar-tools"},
                  h("button",{type:"button",class:"btn btn-ghost btn-sm",onClick:(s,p,_ev)=>{s.theme=s.theme==="dark"?"light":"dark";}},s.theme==="dark"?"☀ Light Theme":"☾ Dark Theme"),
                  h("a",{class:"btn btn-ghost btn-sm",href:"/_lyn/studio","data-reload":""},"⚙ Lyn Studio"),
                  h("a",{class:"btn btn-ghost btn-sm",href:"/_lyn/admin","data-reload":""},"🛡 Admin Console")
                ),
                u?h("div",{class:"persona-box"},
                  h("div",{class:"persona-row"},
                    h("span",{class:"avatar",style:{background:u.avatar_color||"#6366f1"}},p.userInitials||"U"),
                    h("div",{class:"persona-meta"},
                      h("div",{class:"persona-name"},u.name||"User"),
                      h("div",{class:"persona-role"},String(u.role||"").toUpperCase()+" · "+(u.title||""))
                    )
                  ),
                  h("div",{class:"persona-actions"},
                    h("button",{type:"button",class:"btn btn-ghost btn-sm",onClick:(s,p,_ev)=>{s.switcherOpen=!s.switcherOpen;}},"Switch Role"),
                    h("button",{type:"button",class:"btn btn-ghost btn-sm",onClick:async(s,p,_ev)=>{await window.__lyn.callServer("sign_out_user",[]);window.__lyn.navigate("/login",{reload:true});}},"Sign Out")
                  ),
                  s.switcherOpen?h("div",{class:"persona-list"},
                    ...accounts.map(acc=>h("button",{type:"button",class:"persona-opt"+(Number(acc.id)===Number(u.id)?" current":""),onClick:async(s,p,_ev)=>{await window.__lyn.callServer("switch_user",[Number(acc.id)]);window.__lyn.navigate(location.pathname+location.search,{reload:true});}},
                      h("strong",null,acc.name),
                      h("span",{class:"muted small"},String(acc.role||"").toUpperCase())
                    ))
                  ):null
                ):h("div",{class:"persona-box"},h("a",{class:"btn btn-primary btn-block",href:"/login"},"Sign In"))
              );
            },
            1:(s)=>{
              if(!s.toast) return null;
              return __pe.h("div",{class:"toast",style:{"z-index":String(__pe.swift.z_index("toast"))}},
                __pe.h("span",null,s.toast),
                __pe.h("button",{type:"button",class:"toast-close",onClick:(s,p,_ev)=>{s.toast="";}},"×")
              );
            }
          }
        });
        """
        ComponentRegistry.register(ComponentRegistry.Entry(
            name: "KanbanLayout",
            renderer: { props, ctx in
                Page.title("SprintFlow — Zero-JS Lyn Kanban")
                Page.head("<link rel=\"stylesheet\" href=\"/style.css\">")
                let theme = try ctx.context("theme", key: "theme", defaultValue: .string("light"))
                _ = try ctx.context("toast", key: "toast", defaultValue: .string(""))
                _ = ctx.state("switcherOpen", initial: .bool(false))
                let projects = listProjects()
                _ = ctx.live("projects", channel: "projects", initial: .array(projects.map { .object($0) }), rpc: "list_projects")
                if theme.stringValue == "dark" {
                    Page.head("<meta name=\"theme-color\" content=\"#0b1120\">\(darkCssHead)")
                } else {
                    Page.head("<meta name=\"theme-color\" content=\"#f4f6fb\">")
                }
                let user = currentUser()
                let accounts = demoUsers()
                ctx.setProp("user", user.map { .object($0) } ?? .null)
                ctx.setProp("userInitials", .string(user.map { DemoBootstrap.initials($0["name"]?.stringValue ?? "U") } ?? ""))
                ctx.setProp("accounts", .array(accounts.map { .object($0) }))

                let isLogin = Page.path() == "/login"
                let children = props["children"]?.stringValue ?? ""
                let shellCls = isLogin ? "app-shell auth-shell" : "app-shell"
                let mainCls = isLogin ? "main-area auth-main" : "main-area"
                let sidebarSsr = isLogin ? "" : renderSidebarSsr(projects: projects, user: user)
                return """
                <div class="\(shellCls)">
                  \(ctx.reactiveBlock(0, sidebarSsr))
                  <main class="\(mainCls)">\(children)</main>
                  \(ctx.reactiveBlock(1, ""))
                </div>
                """
            },
            minifiedJs: js,
            isInteractive: true,
            sourceFile: "ui/pages/layout.lyns"
        ))
    }

    private static func renderSidebarSsr(projects: [[String: LynValue]], user: [String: LynValue]?) -> String {
        let path = Page.path()
        let navLinks: [(String, String, String)] = [("/", "▦", "Kanban Board"), ("/sprints", "⟳", "Sprints & Backlog"), ("/team", "◎", "Team & Digest"), ("/insights", "◩", "Insights & Cron")]
        let navHtml = navLinks.map { href, ic, label in
            "<a class=\"nav-item\(path == href ? " active" : "")\" href=\"\(href)\"><span class=\"nav-ic\">\(ic)</span>\(label)</a>"
        }.joined()
        let projHtml = projects.map { p in
            let code = Html.escape(p["code"]?.stringValue ?? "SFL")
            let name = Html.escape(p["name"]?.stringValue ?? code)
            let color = Html.escape(p["color"]?.stringValue ?? "#6366f1")
            let cnt = p["open_count"]?.intValue ?? 0
            return "<a class=\"proj-item\" href=\"/?project=\(code)\"><span class=\"dot\" style=\"background:\(color)\"></span><span class=\"proj-name\">\(name)</span><span class=\"proj-badge\">\(cnt)</span></a>"
        }.joined()
        let userBox: String
        if let u = user {
            let name = Html.escape(u["name"]?.stringValue ?? "User")
            let role = Html.escape((u["role"]?.stringValue ?? "").uppercased())
            let title = Html.escape(u["title"]?.stringValue ?? "")
            let color = Html.escape(u["avatar_color"]?.stringValue ?? "#6366f1")
            let ini = Html.escape(DemoBootstrap.initials(u["name"]?.stringValue ?? "U"))
            userBox = """
            <div class="persona-box">
              <div class="persona-row">
                <span class="avatar" style="background:\(color)">\(ini)</span>
                <div class="persona-meta"><div class="persona-name">\(name)</div><div class="persona-role">\(role) · \(title)</div></div>
              </div>
              <div class="persona-actions">
                <button type="button" class="btn btn-ghost btn-sm">Switch Role</button>
                <button type="button" class="btn btn-ghost btn-sm">Sign Out</button>
              </div>
            </div>
            """
        } else {
            userBox = "<div class=\"persona-box\"><a class=\"btn btn-primary btn-block\" href=\"/login\">Sign In</a></div>"
        }
        return """
        <aside class="sidebar">
          <div class="brand"><div class="brand-mark">SF</div><div><div class="brand-name">SprintFlow</div><div class="brand-sub">Zero-JS Lyn Kanban</div></div></div>
          <div class="nav-section">Workspace</div>
          <nav class="nav-list">\(navHtml)</nav>
          <div class="nav-section">Projects</div>
          <div class="proj-list">\(projHtml)</div>
          <div class="sidebar-spacer"></div>
          <div class="sidebar-tools">
            <button type="button" class="btn btn-ghost btn-sm">☾ Dark Theme</button>
            <a class="btn btn-ghost btn-sm" href="/_lyn/studio" data-reload>⚙ Lyn Studio</a>
            <a class="btn btn-ghost btn-sm" href="/_lyn/admin" data-reload>🛡 Admin Console</a>
          </div>
          \(userBox)
        </aside>
        """
    }

    // MARK: - 2. Index (`/`) — Full Drag-and-Drop Kanban + Slide-Over Drawer + Column Modal

    private static func registerIndexPage() {
        let js = """
        window.__lyn&&window.__lyn.register("KanbanIndex",{
          context:{toast:"toast"},
          live:true,
          page:[
            {kind:"title",fn:(s)=>{const c=(s.board&&s.board.project&&s.board.project.code)||"SFL";const pt=s.priorityFilter&&s.priorityFilter!=="ALL"?" · "+s.priorityFilter.toUpperCase():"";return c+" Board"+pt+" — SprintFlow";}}
          ],
          calls:[
            {vars:{data:"metrics",status:"mStatus",error:"mErr",loading:"mLoad"},lazy:false,url:(s)=>"/api/projects/metrics?project="+encodeURIComponent((s.board&&s.board.project&&s.board.project.code)||"SFL"),method:()=>"GET"},
            {vars:{data:"uploadedAtt",status:"upStatus",error:"upErr",loading:"upLoad",progress:"upProgress"},lazy:true,url:(s)=>"/api/tasks/"+Number(s.detailId||0)+"/attachments",method:()=>"POST"}
          ],
          events:[
            {el:0,event:"mount",fn:(s,p)=>{
              const onPop=(e)=>{
                const url=new URL(location.href);
                if(url.pathname!=="/") return;
                const proj=(url.searchParams.get("project")||"SFL").toUpperCase();
                if(proj!==String((s.board&&s.board.project&&s.board.project.code)||"SFL").toUpperCase()) return;
                e.preventDefault();
                s.priorityFilter=url.searchParams.get("priority")||"ALL";
                s.sprintFilter=url.searchParams.get("sprint")||"ALL";
                s.assigneeFilter=url.searchParams.get("assignee")||"0";
                s.search=url.searchParams.get("q")||"";
              };
              const onKey=(e)=>{if(e.key==="Escape"){if(s.drawerOpen){__pe.swift.z_index_release("modal",s.drawerZ);s.drawerOpen=false;}if(s.colModalOpen){__pe.swift.z_index_release("modal",s.colModalZ);s.colModalOpen=false;}}};
              document.addEventListener("lyn:popstate",onPop);
              document.addEventListener("keydown",onKey);
              return ()=>{document.removeEventListener("lyn:popstate",onPop);document.removeEventListener("keydown",onKey);};
            }}
          ],
          blocks:{
            0:(s,p)=>{
              const h=__pe.h;
              const board=s.board||{};
              const proj=board.project||{code:"SFL",name:"SprintFlow Core",description:""};
              const cols=board.columns||[];
              const sprints=board.sprints||[];
              const users=board.users||[];
              const allTasks=board.tasks||[];
              const m=s.metrics||{};
              const canCol=!!p.canManageColumns;
              const canCreate=__pe.swift.is_allowed("tasks.create");
              const canEdit=__pe.swift.is_allowed("tasks.edit");
              const canDelete=__pe.swift.is_allowed("tasks.delete");

              const syncUrl=(pf,sf,af,sq,replace)=>{
                const qs=new URLSearchParams();
                if(proj.code&&proj.code!=="SFL") qs.set("project",proj.code);
                if(pf&&pf!=="ALL") qs.set("priority",pf);
                if(sf&&sf!=="ALL") qs.set("sprint",sf);
                if(af&&af!=="0") qs.set("assignee",af);
                if(sq) qs.set("q",sq);
                const qStr=qs.toString();
                window.__lyn.navigate(qStr?"/?"+qStr:"/",{shallow:true,replace:!!replace});
              };

              const refreshBoard=async(s)=>{
                s.board=await window.__lyn.callServer("load_kanban_board",[proj.code||"SFL"]);
                if(s.__call) s.__call(0);
              };

              const executeMove=async(s,tid,colId,beforeId)=>{
                s.dragId=0;s.dropColId=0;s.dropBeforeId=0;
                if(!tid||!colId) return;
                const res=await window.__lyn.callServer("move_kanban_task",[Number(tid),Number(colId),Number(beforeId||0)]);
                await refreshBoard(s);
                if(res&&res.wipExceeded){
                  s.toast="⚠ WIP limit exceeded in "+res.columnName+" ("+res.columnCount+"/"+res.wipLimit+")";
                } else {
                  s.toast="Moved task to "+(res&&res.columnName||"column");
                }
              };

              const openDrawer=async(s,tid)=>{
                const d=await window.__lyn.callServer("get_task_detail",[Number(tid)]);
                s.detailId=Number(d.id);s.detailCode=d.code||"";s.detailTitle=d.title||"";s.detailDesc=d.description||"";
                s.detailColId=String(d.column_id||"");s.detailSprintId=String(d.sprint_id||0);
                s.detailPriority=d.priority||"medium";s.detailType=d.type||"feature";s.detailPts=String(d.story_points??3);
                s.detailAssigneeId=String(d.assignee_id||0);s.detailDue=d.due_date||"";s.detailLabels=d.labels||"";
                s.detailChecklist=d.checklist||[];s.detailComments=d.comments||[];s.detailAttachments=d.attachments||[];
                s.newCheckText="";s.newCommentText="";s.detailErr="";
                s.drawerZ=__pe.swift.z_index_next("modal");s.drawerOpen=true;
              };

              const closeDrawer=(s)=>{__pe.swift.z_index_release("modal",s.drawerZ);s.drawerOpen=false;};

              const openColModal=(s,col)=>{
                if(col){s.colEditId=Number(col.id);s.colEditName=col.name||"";s.colEditColor=col.color||"#64748b";s.colEditWip=String(col.wip_limit||0);}
                else{s.colEditId=0;s.colEditName="";s.colEditColor="#4f46e5";s.colEditWip="0";}
                s.colErr="";s.colModalZ=__pe.swift.z_index_next("modal");s.colModalOpen=true;
              };

              const filtered=allTasks.filter(t=>{
                if(s.priorityFilter&&s.priorityFilter!=="ALL"&&t.priority!==s.priorityFilter) return false;
                if(s.sprintFilter&&s.sprintFilter!=="ALL"){
                  if(s.sprintFilter==="BACKLOG"){if(Number(t.sprint_id||0)!==0) return false;}
                  else if(String(t.sprint_id||0)!==String(s.sprintFilter)) return false;
                }
                if(s.assigneeFilter&&s.assigneeFilter!=="0"){
                  if(s.assigneeFilter==="UNASSIGNED"){if(Number(t.assignee_id||0)!==0) return false;}
                  else if(String(t.assignee_id||0)!==String(s.assigneeFilter)) return false;
                }
                if(s.search){
                  const q=s.search.toLowerCase();
                  const hay=(String(t.code||"")+" "+String(t.title||"")+" "+String(t.labels_csv||"")+" "+String(t.assignee_name||"")).toLowerCase();
                  if(!hay.includes(q)) return false;
                }
                return true;
              });

              const doneColIds=new Set(cols.filter(c=>c.is_done).map(c=>Number(c.id)));
              const openCnt=m.openTasks!=null?m.openTasks:allTasks.filter(t=>!doneColIds.has(Number(t.column_id))).length;
              const compPct=m.completionPct!=null?m.completionPct:0;
              const unassCnt=m.unassignedTasks!=null?m.unassignedTasks:allTasks.filter(t=>!doneColIds.has(Number(t.column_id))&&!t.assignee_id).length;
              const alertsCnt=(Number(m.wipAlerts||0)+Number(m.overdueTasks||0));

              return h("div",{class:"page"},
                h("header",{class:"page-head"},
                  h("div",null,
                    h("div",{class:"row-gap"},
                      h("span",{class:"proj-key-badge",style:{background:proj.color||"#6366f1"}},proj.code||"SFL"),
                      h("h1",null,proj.name||"SprintFlow")
                    ),
                    h("p",{class:"muted"},proj.description||"")
                  ),
                  h("div",{class:"head-actions"},
                    canCol?h("button",{type:"button",class:"btn btn-ghost",onClick:(s,p,_ev)=>openColModal(s,null)},"+ Add Column"):null,
                    canCreate?h("button",{type:"button",class:"btn btn-primary",onClick:(s,p,_ev)=>{const firstCol=cols[1]||cols[0];if(firstCol){s.quickColId=Number(firstCol.id);s.quickTitle="";}}},"+ New Task"):null
                  )
                ),
                h("section",{class:"kpi-strip"},
                  h("div",{class:"kpi-card"},h("div",{class:"kpi-label"},"Open Tasks"),h("div",{class:"kpi-val"},String(openCnt)),h("div",{class:"kpi-sub"},String(m.doneTasks??0)+" completed")),
                  h("div",{class:"kpi-card"},h("div",{class:"kpi-label"},"Sprint Completion"),h("div",{class:"kpi-val"},String(compPct)+"%"),h("div",{class:"kpi-sub"},String(m.donePoints??0)+" / "+String(m.totalPoints??0)+" pts")),
                  h("div",{class:"kpi-card"},h("div",{class:"kpi-label"},"Unassigned"),h("div",{class:"kpi-val text-warn"},String(unassCnt)),h("div",{class:"kpi-sub"},"Ready for auto-balance")),
                  h("div",{class:"kpi-card"},h("div",{class:"kpi-label"},"Alerts (WIP / Overdue)"),h("div",{class:"kpi-val"+(alertsCnt>0?" text-danger":"")},String(alertsCnt)),h("div",{class:"kpi-sub"},String(m.wipAlerts??0)+" WIP · "+String(m.overdueTasks??0)+" overdue"))
                ),
                h("section",{class:"toolbar"},
                  h("div",{class:"filter-group"},
                    ...["ALL","urgent","high","medium","low"].map(pr=>h("button",{type:"button",class:"chip"+(s.priorityFilter===pr?" active":""),onClick:(s,p,_ev)=>{s.priorityFilter=pr;syncUrl(pr,s.sprintFilter,s.assigneeFilter,s.search,false);}},pr==="ALL"?"All Priorities":pr.charAt(0).toUpperCase()+pr.slice(1)))
                  ),
                  h("div",{class:"toolbar-right"},
                    h("select",{class:"compact-select",value:s.sprintFilter,onChange:(s,p,e)=>{s.sprintFilter=e.target.value;syncUrl(s.priorityFilter,e.target.value,s.assigneeFilter,s.search,false);}},
                      h("option",{value:"ALL"},"All Sprints"),
                      h("option",{value:"BACKLOG"},"Backlog Only"),
                      ...sprints.map(sp=>h("option",{value:String(sp.id)},sp.name+" ("+sp.status+")"))
                    ),
                    h("select",{class:"compact-select",value:s.assigneeFilter,onChange:(s,p,e)=>{s.assigneeFilter=e.target.value;syncUrl(s.priorityFilter,s.sprintFilter,e.target.value,s.search,false);}},
                      h("option",{value:"0"},"All Assignees"),
                      h("option",{value:"UNASSIGNED"},"Unassigned"),
                      ...users.map(u=>h("option",{value:String(u.id)},u.name))
                    ),
                    h("input",{type:"search",class:"search-input",placeholder:"Search code, title, label...",value:s.search||"",onInput:(s,p,e)=>{s.search=e.target.value;syncUrl(s.priorityFilter,s.sprintFilter,s.assigneeFilter,e.target.value,true);}})
                  )
                ),
                h("section",{class:"kanban-board"},
                  ...cols.map(col=>{
                    const colTasks=filtered.filter(t=>Number(t.column_id)===Number(col.id));
                    const totalColCount=allTasks.filter(t=>Number(t.column_id)===Number(col.id)).length;
                    const wip=Number(col.wip_limit||0);
                    const exceeded=wip>0&&totalColCount>wip;
                    const isDrop=Number(s.dropColId)===Number(col.id)&&Number(s.dropBeforeId)===0;
                    return h("div",{
                      class:"kanban-col"+(isDrop?" drop-target":"")+(exceeded?" wip-exceeded":""),
                      "data-col-id":String(col.id),
                      onDragOver:(s,p,e)=>{e.preventDefault();s.dropColId=Number(col.id);s.dropBeforeId=0;},
                      onDrop:(s,p,e)=>{e.preventDefault();const tid=Number(s.dragId)||(e.dataTransfer?Number(e.dataTransfer.getData("text/plain")):0);executeMove(s,tid,Number(col.id),0);}
                    },
                      h("div",{class:"col-head"},
                        h("div",{class:"row-gap"},
                          h("span",{class:"dot",style:{background:col.color||"#64748b"}}),
                          h("h2",{class:"col-title"},col.name),
                          h("span",{class:"col-count"+(exceeded?" wip-warn":"")},wip>0?(totalColCount+"/"+wip):String(colTasks.length))
                        ),
                        h("div",{class:"row-gap"},
                          canCol?h("button",{type:"button",class:"icon-btn",title:"Edit Column",onClick:(s,p,_ev)=>openColModal(s,col)},"✎"):null,
                          canCreate?h("button",{type:"button",class:"icon-btn",title:"Quick Add Task",onClick:(s,p,_ev)=>{s.quickColId=Number(s.quickColId)===Number(col.id)?0:Number(col.id);s.quickTitle="";}},"+"):null
                        )
                      ),
                      Number(s.quickColId)===Number(col.id)?h("form",{class:"quick-form",onSubmit:async(s,p,e)=>{
                        e.preventDefault();
                        if(!(s.quickTitle||"").trim()) return;
                        const created=await window.__lyn.callServer("quick_create_task",[Number(proj.id),Number(col.id),s.quickTitle.trim(),Number(board.activeSprintId||0)]);
                        s.quickColId=0;s.quickTitle="";
                        await refreshBoard(s);
                        s.toast="Created "+(created&&created.code||"task");
                      }},
                        h("input",{class:"quick-input",placeholder:"Task title...",value:s.quickTitle||"",onInput:(s,p,e)=>{s.quickTitle=e.target.value;}}),
                        h("div",{class:"row-gap"},
                          h("button",{type:"submit",class:"btn btn-primary btn-sm"},"Add"),
                          h("button",{type:"button",class:"btn btn-ghost btn-sm",onClick:(s,p,_ev)=>{s.quickColId=0;}},"Cancel")
                        )
                      ):null,
                      h("div",{class:"col-cards"},
                        colTasks.length===0?h("div",{class:"empty-col"},"Drop task here"):
                        colTasks.map(task=>{
                          const isDragging=Number(s.dragId)===Number(task.id);
                          const isDropBefore=Number(s.dropColId)===Number(col.id)&&Number(s.dropBeforeId)===Number(task.id);
                          return h("article",{
                            key:String(task.id),
                            class:"task-card prio-border-"+(task.priority||"medium")+(isDragging?" dragging":"")+(isDropBefore?" drop-before":""),
                            "data-task-id":String(task.id),
                            draggable:"true",
                            onDragStart:(s,p,e)=>{s.dragId=Number(task.id);if(e.dataTransfer){e.dataTransfer.effectAllowed="move";e.dataTransfer.setData("text/plain",String(task.id));}},
                            onDragOver:(s,p,e)=>{e.preventDefault();e.stopPropagation();s.dropColId=Number(col.id);s.dropBeforeId=Number(task.id);},
                            onDrop:(s,p,e)=>{e.preventDefault();e.stopPropagation();const tid=Number(s.dragId)||(e.dataTransfer?Number(e.dataTransfer.getData("text/plain")):0);executeMove(s,tid,Number(col.id),Number(task.id));},
                            onDragEnd:(s,p,_ev)=>{s.dragId=0;s.dropColId=0;s.dropBeforeId=0;},
                            onClick:(s,p,_ev)=>openDrawer(s,task.id)
                          },
                            h("div",{class:"card-top"},
                              h("span",{class:"task-code"},task.code),
                              h("span",{class:"type-pill type-"+(task.type||"feature")},task.type),
                              h("span",{class:"pts-pill"},String(task.story_points||0)+"pt")
                            ),
                            h("h3",{class:"card-title"},task.title),
                            (task.labels&&task.labels.length>0)?h("div",{class:"label-row"},...task.labels.slice(0,3).map(lb=>h("span",{class:"label-chip"},lb))):null,
                            h("div",{class:"card-foot"},
                              h("div",{class:"card-meta"},
                                h("span",{class:"prio-dot prio-"+(task.priority||"medium"),title:task.priority}),
                                Number(task.check_total)>0?h("span",{class:"meta-tag"+(task.check_done===task.check_total?" meta-done":"")},"☑ "+task.check_done+"/"+task.check_total):null,
                                Number(task.comments_count)>0?h("span",{class:"meta-tag"},"💬 "+task.comments_count):null,
                                Number(task.attachments_count)>0?h("span",{class:"meta-tag"},"📎 "+task.attachments_count):null,
                                task.due_date?h("span",{class:"meta-tag"+(task.is_overdue?" meta-overdue":"")},"📅 "+task.due_date):null
                              ),
                              h("div",{class:"card-controls"},
                                Number(col.prev_col_id)>0?h("button",{type:"button",class:"move-btn",title:"Move left",onClick:(s,p,e)=>{e.stopPropagation();executeMove(s,task.id,Number(col.prev_col_id),0);}},"←"):null,
                                Number(col.next_col_id)>0?h("button",{type:"button",class:"move-btn",title:"Move right",onClick:(s,p,e)=>{e.stopPropagation();executeMove(s,task.id,Number(col.next_col_id),0);}},"→"):null,
                                task.assignee_initials?h("span",{class:"mini-avatar",style:{background:task.assignee_color||"#64748b"},title:task.assignee_name},task.assignee_initials):null
                              )
                            )
                          );
                        })
                      )
                    );
                  })
                ),
                s.drawerOpen?h("div",{class:"drawer-backdrop",style:{"z-index":String(s.drawerZ)},onClick:(s,p,e)=>{if(e.target===e.currentTarget) closeDrawer(s);}},
                  h("div",{class:"drawer-panel",role:"dialog","aria-modal":"true"},
                    h("div",{class:"drawer-head"},
                      h("div",{class:"row-gap"},h("span",{class:"task-code"},s.detailCode),h("strong",null,"Task Details")),
                      h("button",{type:"button",class:"icon-btn",onClick:closeDrawer},"×")
                    ),
                    h("div",{class:"drawer-body"},
                      s.detailErr?h("div",{class:"alert alert-danger"},s.detailErr):null,
                      h("form",{class:"stack",onSubmit:async(s,p,e)=>{
                        e.preventDefault();s.detailSaving=true;s.detailErr="";
                        try{
                          await window.__lyn.callServer("save_task_detail",[Number(s.detailId),s.detailTitle,s.detailDesc,Number(s.detailColId),Number(s.detailSprintId||0),s.detailPriority,s.detailType,Number(s.detailPts||0),Number(s.detailAssigneeId||0),s.detailDue||"",s.detailLabels||""]);
                          await refreshBoard(s);s.toast="Saved "+s.detailCode;closeDrawer(s);
                        }catch(err){s.detailErr=err.message||"Failed to save";}
                        finally{s.detailSaving=false;}
                      }},
                        h("label",{class:"field"},h("span",null,"Title"),h("input",{value:s.detailTitle,onInput:(s,p,e)=>{s.detailTitle=e.target.value;}})),
                        h("label",{class:"field"},h("span",null,"Description"),h("textarea",{rows:"3",value:s.detailDesc,onInput:(s,p,e)=>{s.detailDesc=e.target.value;}})),
                        h("div",{class:"form-grid-2"},
                          h("label",{class:"field"},h("span",null,"Column"),h("select",{value:s.detailColId,onChange:(s,p,e)=>{s.detailColId=e.target.value;}},...cols.map(c=>h("option",{value:String(c.id)},c.name)))),
                          h("label",{class:"field"},h("span",null,"Sprint"),h("select",{value:s.detailSprintId,onChange:(s,p,e)=>{s.detailSprintId=e.target.value;}},h("option",{value:"0"},"Backlog"),...sprints.map(sp=>h("option",{value:String(sp.id)},sp.name))))
                        ),
                        h("div",{class:"form-grid-3"},
                          h("label",{class:"field"},h("span",null,"Priority"),h("select",{value:s.detailPriority,onChange:(s,p,e)=>{s.detailPriority=e.target.value;}},...["urgent","high","medium","low"].map(x=>h("option",{value:x},x)))),
                          h("label",{class:"field"},h("span",null,"Type"),h("select",{value:s.detailType,onChange:(s,p,e)=>{s.detailType=e.target.value;}},...["feature","bug","chore","spike"].map(x=>h("option",{value:x},x)))),
                          h("label",{class:"field"},h("span",null,"Story Points"),h("input",{type:"number",min:"0",max:"40",value:s.detailPts,onInput:(s,p,e)=>{s.detailPts=e.target.value;}}))
                        ),
                        h("div",{class:"form-grid-2"},
                          h("label",{class:"field"},h("span",null,"Assignee"),h("select",{value:s.detailAssigneeId,onChange:(s,p,e)=>{s.detailAssigneeId=e.target.value;}},h("option",{value:"0"},"Unassigned"),...users.map(u=>h("option",{value:String(u.id)},u.name)))),
                          h("label",{class:"field"},h("span",null,"Due Date"),h("input",{type:"date",value:s.detailDue,onInput:(s,p,e)=>{s.detailDue=e.target.value;}}))
                        ),
                        h("label",{class:"field"},h("span",null,"Labels (comma-separated)"),h("input",{value:s.detailLabels,onInput:(s,p,e)=>{s.detailLabels=e.target.value;}})),
                        h("div",{class:"row-between"},
                          canDelete?h("button",{type:"button",class:"btn btn-danger btn-sm",onClick:async(s,p,_ev)=>{await window.__lyn.callServer("delete_kanban_task",[Number(s.detailId)]);await refreshBoard(s);s.toast="Deleted "+s.detailCode;closeDrawer(s);}},"Delete Task"):h("span",null,""),
                          canEdit?h("button",{type:"submit",class:"btn btn-primary",disabled:s.detailSaving},s.detailSaving?"Saving...":"Save Changes"):null
                        )
                      ),
                      h("hr",{class:"divider"}),
                      h("div",{class:"drawer-section"},
                        h("h3",null,"Subtask Checklist"),
                        h("div",{class:"checklist"},
                          ...(s.detailChecklist||[]).map((ck,idx)=>h("label",{class:"check-row"+(ck.done?" done":"")},
                            h("input",{type:"checkbox",checked:!!ck.done,onChange:async(s,p,_ev)=>{s.detailChecklist=await window.__lyn.callServer("toggle_checklist_item",[Number(s.detailId),idx]);await refreshBoard(s);}}),
                            h("span",null,ck.text)
                          ))
                        ),
                        h("form",{class:"inline-form",onSubmit:async(s,p,e)=>{e.preventDefault();if(!(s.newCheckText||"").trim()) return;s.detailChecklist=await window.__lyn.callServer("add_checklist_item",[Number(s.detailId),s.newCheckText.trim()]);s.newCheckText="";await refreshBoard(s);}},
                          h("input",{placeholder:"Add subtask...",value:s.newCheckText||"",onInput:(s,p,e)=>{s.newCheckText=e.target.value;}}),
                          h("button",{type:"submit",class:"btn btn-ghost btn-sm"},"Add")
                        )
                      ),
                      h("hr",{class:"divider"}),
                      h("div",{class:"drawer-section"},
                        h("h3",null,"Attachments (Live Progress)"),
                        h("div",{class:"upload-box"},
                          h("input",{type:"file",onChange:async(s,p,e)=>{
                            const file=e.target.files&&e.target.files[0];if(!file) return;
                            await s.__call(1,file);
                            const d=await window.__lyn.callServer("get_task_detail",[Number(s.detailId)]);
                            s.detailAttachments=d.attachments||[];await refreshBoard(s);s.toast="Uploaded "+file.name;
                          }}),
                          (s.upLoad||Number(s.upProgress)>0)?h("div",{class:"progress-track"},h("div",{class:"progress-fill",style:{width:String(s.upProgress||0)+"%"}})):null,
                          s.upErr?h("div",{class:"alert alert-danger"},s.upErr):null
                        ),
                        h("div",{class:"att-list"},
                          ...(s.detailAttachments||[]).map(att=>h("div",{class:"att-item"},
                            h("a",{href:att.download_url,"data-reload":""},"📎 "+att.file_name),
                            h("span",{class:"muted small"},String(att.size_kb)+" KB")
                          ))
                        )
                      ),
                      h("hr",{class:"divider"}),
                      h("div",{class:"drawer-section"},
                        h("h3",null,"Discussion"),
                        h("div",{class:"comment-list"},
                          ...(s.detailComments||[]).map(cm=>h("div",{class:"comment-card"},
                            h("div",{class:"row-between"},h("strong",null,cm.author),h("span",{class:"muted small"},cm.at)),
                            h("p",null,cm.body)
                          ))
                        ),
                        h("form",{class:"inline-form",onSubmit:async(s,p,e)=>{e.preventDefault();if(!(s.newCommentText||"").trim()) return;s.detailComments=await window.__lyn.callServer("add_task_comment",[Number(s.detailId),s.newCommentText.trim()]);s.newCommentText="";await refreshBoard(s);}},
                          h("input",{placeholder:"Write a comment...",value:s.newCommentText||"",onInput:(s,p,e)=>{s.newCommentText=e.target.value;}}),
                          h("button",{type:"submit",class:"btn btn-primary btn-sm"},"Post")
                        )
                      )
                    )
                  )
                ):null,
                s.colModalOpen?h("div",{class:"modal-backdrop",style:{"z-index":String(s.colModalZ)},onClick:(s,p,e)=>{if(e.target===e.currentTarget){__pe.swift.z_index_release("modal",s.colModalZ);s.colModalOpen=false;}}},
                  h("div",{class:"modal-card"},
                    h("div",{class:"modal-head"},
                      h("h2",null,Number(s.colEditId)>0?"Edit Column":"Add Column"),
                      h("button",{type:"button",class:"icon-btn",onClick:(s,p,_ev)=>{__pe.swift.z_index_release("modal",s.colModalZ);s.colModalOpen=false;}},"×")
                    ),
                    s.colErr?h("div",{class:"alert alert-danger"},s.colErr):null,
                    h("form",{class:"stack",onSubmit:async(s,p,e)=>{
                      e.preventDefault();
                      try{
                        await window.__lyn.callServer("save_board_column",[Number(proj.id),Number(s.colEditId||0),s.colEditName,s.colEditColor,Number(s.colEditWip||0)]);
                        __pe.swift.z_index_release("modal",s.colModalZ);s.colModalOpen=false;await refreshBoard(s);s.toast="Saved column";
                      }catch(err){s.colErr=err.message||"Failed";}
                    }},
                      h("label",{class:"field"},h("span",null,"Column Name"),h("input",{value:s.colEditName,onInput:(s,p,e)=>{s.colEditName=e.target.value;}})),
                      h("div",{class:"form-grid-2"},
                        h("label",{class:"field"},h("span",null,"Accent Color"),h("input",{type:"color",value:s.colEditColor,onInput:(s,p,e)=>{s.colEditColor=e.target.value;}})),
                        h("label",{class:"field"},h("span",null,"WIP Limit (0 = none)"),h("input",{type:"number",min:"0",max:"50",value:s.colEditWip,onInput:(s,p,e)=>{s.colEditWip=e.target.value;}}))
                      ),
                      h("div",{class:"row-between"},
                        h("button",{type:"button",class:"btn btn-ghost",onClick:(s,p,_ev)=>{__pe.swift.z_index_release("modal",s.colModalZ);s.colModalOpen=false;}},"Cancel"),
                        h("button",{type:"submit",class:"btn btn-primary"},"Save Column")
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
            name: "KanbanIndex",
            renderer: { props, ctx in
                guard currentUser() != nil else { try Page.redirect("/login") }
                let project = (props["project"]?.stringValue ?? "SFL").uppercased()
                let priority = props["priority"]?.stringValue ?? "ALL"
                let sprint = props["sprint"]?.stringValue ?? "ALL"
                let assignee = props["assignee"]?.stringValue ?? "0"
                let q = props["q"]?.stringValue ?? ""
                let board = loadKanbanBoard(projectCode: project)
                let projCode = board["project"]?["code"]?.stringValue ?? "SFL"
                Page.title("\(projCode) Board — SprintFlow")

                _ = ctx.live("board", channel: "tasks", initial: .object(board), rpc: "load_kanban_board", args: [.string(projCode)])
                _ = try ctx.context("toast", key: "toast", defaultValue: .string(""))
                ctx.registerCall(dataVar: "metrics", statusVar: "mStatus", errorVar: "mErr", loadingVar: "mLoad", progressVar: nil, initial: .object(projectMetricsData(projectCode: projCode) ?? [:]))
                ctx.registerCall(dataVar: "uploadedAtt", statusVar: "upStatus", errorVar: "upErr", loadingVar: "upLoad", progressVar: "upProgress", initial: .null)

                _ = ctx.state("priorityFilter", initial: .string(priority))
                _ = ctx.state("sprintFilter", initial: .string(sprint))
                _ = ctx.state("assigneeFilter", initial: .string(assignee))
                _ = ctx.state("search", initial: .string(q))
                _ = ctx.state("dragId", initial: .int(0))
                _ = ctx.state("dropColId", initial: .int(0))
                _ = ctx.state("dropBeforeId", initial: .int(0))
                _ = ctx.state("quickColId", initial: .int(0))
                _ = ctx.state("quickTitle", initial: .string(""))
                _ = ctx.state("drawerOpen", initial: .bool(false))
                _ = ctx.state("drawerZ", initial: .int(Int64(ZIndex.layer("modal"))))
                _ = ctx.state("detailId", initial: .int(0))
                _ = ctx.state("detailCode", initial: .string(""))
                _ = ctx.state("detailTitle", initial: .string(""))
                _ = ctx.state("detailDesc", initial: .string(""))
                _ = ctx.state("detailColId", initial: .string(""))
                _ = ctx.state("detailSprintId", initial: .string("0"))
                _ = ctx.state("detailPriority", initial: .string("medium"))
                _ = ctx.state("detailType", initial: .string("feature"))
                _ = ctx.state("detailPts", initial: .string("3"))
                _ = ctx.state("detailAssigneeId", initial: .string("0"))
                _ = ctx.state("detailDue", initial: .string(""))
                _ = ctx.state("detailLabels", initial: .string(""))
                _ = ctx.state("detailChecklist", initial: .array([]))
                _ = ctx.state("detailComments", initial: .array([]))
                _ = ctx.state("detailAttachments", initial: .array([]))
                _ = ctx.state("newCheckText", initial: .string(""))
                _ = ctx.state("newCommentText", initial: .string(""))
                _ = ctx.state("detailSaving", initial: .bool(false))
                _ = ctx.state("detailErr", initial: .string(""))
                _ = ctx.state("colModalOpen", initial: .bool(false))
                _ = ctx.state("colModalZ", initial: .int(Int64(ZIndex.layer("modal"))))
                _ = ctx.state("colEditId", initial: .int(0))
                _ = ctx.state("colEditName", initial: .string(""))
                _ = ctx.state("colEditColor", initial: .string("#64748b"))
                _ = ctx.state("colEditWip", initial: .string("0"))
                _ = ctx.state("colErr", initial: .string(""))
                ctx.setProp("canManageColumns", .bool(Permissions.allowed("board.manage_columns")))

                let ssrHtml = renderBoardSsr(board: board)
                return "<div data-pe-e=\"0\">\(ctx.reactiveBlock(0, ssrHtml))</div>"
            },
            minifiedJs: js,
            isInteractive: true,
            sourceFile: "ui/pages/index.lyns"
        ))
    }

    private static func renderBoardSsr(board: [String: LynValue]) -> String {
        let proj = board["project"]?.dictionaryValue ?? [:]
        let cols = board["columns"]?.arrayValue ?? []
        let tasks = board["tasks"]?.arrayValue ?? []
        let colsHtml = cols.map { col -> String in
            let cid = col["id"]?.intValue ?? 0
            let colTasks = tasks.filter { $0["column_id"]?.intValue == cid }
            let cards = colTasks.map { t in
                "<article class=\"task-card prio-border-\(Html.escape(t["priority"]?.stringValue ?? "medium"))\" data-task-id=\"\(t["id"]?.intValue ?? 0)\" draggable=\"true\"><div class=\"card-top\"><span class=\"task-code\">\(Html.escape(t["code"]?.stringValue ?? ""))</span><span class=\"type-pill type-\(Html.escape(t["type"]?.stringValue ?? "feature"))\">\(Html.escape(t["type"]?.stringValue ?? ""))</span><span class=\"pts-pill\">\(t["story_points"]?.intValue ?? 0)pt</span></div><h3 class=\"card-title\">\(Html.escape(t["title"]?.stringValue ?? ""))</h3></article>"
            }.joined()
            return "<div class=\"kanban-col\" data-col-id=\"\(cid)\"><div class=\"col-head\"><div class=\"row-gap\"><span class=\"dot\" style=\"background:\(Html.escape(col["color"]?.stringValue ?? "#64748b"))\"></span><h2 class=\"col-title\">\(Html.escape(col["name"]?.stringValue ?? ""))</h2><span class=\"col-count\">\(colTasks.count)</span></div></div><div class=\"col-cards\">\(cards.isEmpty ? "<div class=\"empty-col\">Drop task here</div>" : cards)</div></div>"
        }.joined()
        return """
        <div class="page">
          <header class="page-head">
            <div><div class="row-gap"><span class="proj-key-badge" style="background:\(Html.escape(proj["color"]?.stringValue ?? "#6366f1"))">\(Html.escape(proj["code"]?.stringValue ?? "SFL"))</span><h1>\(Html.escape(proj["name"]?.stringValue ?? "SprintFlow"))</h1></div><p class="muted">\(Html.escape(proj["description"]?.stringValue ?? ""))</p></div>
          </header>
          <section class="kanban-board">\(colsHtml)</section>
        </div>
        """
    }

    // MARK: - 3. Sprints (`/sprints`)

    private static func registerSprintsPage() {
        let js = """
        window.__lyn&&window.__lyn.register("KanbanSprints",{
          context:{toast:"toast"},
          live:true,
          blocks:{
            0:(s,p)=>{
              const h=__pe.h;
              const data=s.data||{};
              const proj=data.project||{id:1,code:"SFL",name:"SprintFlow Core"};
              const projects=data.projects||[];
              const sprints=data.sprints||[];
              const backlog=data.backlog||[];
              const activeSpId=Number(data.activeSprintId||0);
              const isLead=!!p.isLead;

              const refresh=async(s)=>{s.data=await window.__lyn.callServer("load_sprints_overview",[proj.code||"SFL"]);};
              const moveToSprint=async(s,tid,sid)=>{
                s.dragTaskId=0;s.dropSprintId=-1;
                if(!tid) return;
                await window.__lyn.callServer("assign_task_sprint",[Number(tid),Number(sid)]);
                await refresh(s);s.toast=sid>0?"Assigned task to sprint":"Moved task to Product Backlog";
              };

              return h("div",{class:"page"},
                h("header",{class:"page-head"},
                  h("div",null,h("h1",null,"Sprints & Backlog — "+(proj.name||proj.code)),h("p",{class:"muted"},"Drag tasks between sprints and backlog, roll over unfinished work, or auto-balance capacity.")),
                  h("div",{class:"head-actions"},
                    ...projects.map(pr=>h("a",{class:"chip"+(pr.code===proj.code?" active":""),href:"/sprints?project="+encodeURIComponent(pr.code)},pr.code)),
                    isLead?h("button",{type:"button",class:"btn btn-ghost",disabled:s.balLoading,onClick:async(s,p,_ev)=>{
                      s.balLoading=true;
                      try{
                        const d=await window.__lyn.callServer("dispatch_auto_balance",[Number(proj.id)]);
                        await window.__lyn.callServer("process_kanban_jobs",[3]);
                        s.balJobId=Number(d.jobId||0);await refresh(s);s.toast="Auto-balance completed (Job #"+s.balJobId+")";
                      }finally{s.balLoading=false;}
                    }},s.balLoading?"Balancing...":"⚡ Auto-Balance Unassigned"):null,
                    isLead?h("button",{type:"button",class:"btn btn-primary",onClick:(s,p,_ev)=>{s.modalZ=__pe.swift.z_index_next("modal");s.modalOpen=true;}},"+ New Sprint"):null
                  )
                ),
                Number(s.balJobId)>0?h("div",{class:"alert alert-ok row-between"},
                  h("span",null,"Auto-balance job #"+s.balJobId+" finished."),
                  h("a",{class:"btn btn-ghost btn-sm",href:"/jobs/"+s.balJobId},"Inspect Job →")
                ):null,
                h("div",{class:"sprint-stack"},
                  ...sprints.map(sp=>h("section",{
                    class:"panel"+(Number(s.dropSprintId)===Number(sp.id)?" drop-target":""),
                    onDragOver:(s,p,e)=>{e.preventDefault();s.dropSprintId=Number(sp.id);},
                    onDrop:(s,p,e)=>{e.preventDefault();const tid=Number(s.dragTaskId)||(e.dataTransfer?Number(e.dataTransfer.getData("text/plain")):0);moveToSprint(s,tid,Number(sp.id));}
                  },
                    h("div",{class:"row-between"},
                      h("div",null,
                        h("div",{class:"row-gap"},h("h2",null,sp.name),h("span",{class:"pill pill-"+sp.status},String(sp.status||"").toUpperCase())),
                        h("p",{class:"muted small"},sp.start_date+" → "+sp.end_date+(sp.goal?" · "+sp.goal:""))
                      ),
                      h("div",{class:"row-gap"},
                        h("span",{class:"muted small"},String(sp.done_pts||0)+"/"+String(sp.total_pts||0)+" pts ("+String(sp.pct||0)+"%)"),
                        (isLead&&sp.status==="planned")?h("button",{type:"button",class:"btn btn-primary btn-sm",onClick:async(s,p,_ev)=>{await window.__lyn.callServer("transition_sprint",[Number(sp.id),"active"]);await refresh(s);s.toast="Started "+sp.name;}},"Start Sprint"):null,
                        (isLead&&sp.status==="active")?h("button",{type:"button",class:"btn btn-ghost btn-sm",onClick:async(s,p,_ev)=>{const r=await window.__lyn.callServer("transition_sprint",[Number(sp.id),"completed"]);await refresh(s);s.toast="Completed "+sp.name+(r&&r.rolledOver?" ("+r.rolledOver+" rolled over)":"");}},"Complete Sprint"):null
                      )
                    ),
                    h("div",{class:"progress-track",style:{margin:"10px 0"}},h("div",{class:"progress-fill",style:{width:String(sp.pct||0)+"%"}})),
                    h("div",{class:"sprint-rows"},
                      ...(sp.tasks||[]).map(t=>h("div",{
                        class:"sprint-row"+(t.is_done?" row-done":""),
                        draggable:"true",
                        onDragStart:(s,p,e)=>{s.dragTaskId=Number(t.id);if(e.dataTransfer) e.dataTransfer.setData("text/plain",String(t.id));},
                        onDragEnd:(s,p,_ev)=>{s.dragTaskId=0;s.dropSprintId=-1;}
                      },
                        h("div",{class:"row-gap"},
                          h("span",{class:"task-code"},t.code),
                          h("strong",null,t.title),
                          h("span",{class:"pill pill-subtle"},t.col_name||"")
                        ),
                        h("div",{class:"row-gap"},
                          h("span",{class:"pts-pill"},String(t.story_points||0)+"pt"),
                          t.assignee_name?h("span",{class:"muted small"},t.assignee_name):h("span",{class:"muted small"},"Unassigned"),
                          h("button",{type:"button",class:"btn btn-ghost btn-sm",onClick:(s,p,_ev)=>moveToSprint(s,t.id,0)},"→ Backlog")
                        )
                      ))
                    )
                  )),
                  h("section",{
                    class:"panel"+(Number(s.dropSprintId)===0?" drop-target":""),
                    onDragOver:(s,p,e)=>{e.preventDefault();s.dropSprintId=0;},
                    onDrop:(s,p,e)=>{e.preventDefault();const tid=Number(s.dragTaskId)||(e.dataTransfer?Number(e.dataTransfer.getData("text/plain")):0);moveToSprint(s,tid,0);}
                  },
                    h("div",{class:"row-between"},h("h2",null,"Product Backlog ("+backlog.length+")"),h("span",{class:"muted small"},"Drop here to unschedule from sprint")),
                    h("div",{class:"sprint-rows",style:{"margin-top":"10px"}},
                      ...backlog.map(t=>h("div",{
                        class:"sprint-row",
                        draggable:"true",
                        onDragStart:(s,p,e)=>{s.dragTaskId=Number(t.id);if(e.dataTransfer) e.dataTransfer.setData("text/plain",String(t.id));},
                        onDragEnd:(s,p,_ev)=>{s.dragTaskId=0;s.dropSprintId=-1;}
                      },
                        h("div",{class:"row-gap"},h("span",{class:"task-code"},t.code),h("strong",null,t.title)),
                        h("div",{class:"row-gap"},
                          h("span",{class:"pts-pill"},String(t.story_points||0)+"pt"),
                          activeSpId>0?h("button",{type:"button",class:"btn btn-primary btn-sm",onClick:(s,p,_ev)=>moveToSprint(s,t.id,activeSpId)},"+ Active Sprint"):null
                        )
                      ))
                    )
                  )
                ),
                s.modalOpen?h("div",{class:"modal-backdrop",style:{"z-index":String(s.modalZ)},onClick:(s,p,e)=>{if(e.target===e.currentTarget){__pe.swift.z_index_release("modal",s.modalZ);s.modalOpen=false;}}},
                  h("div",{class:"modal-card"},
                    h("div",{class:"modal-head"},h("h2",null,"New Sprint"),h("button",{type:"button",class:"icon-btn",onClick:(s,p,_ev)=>{__pe.swift.z_index_release("modal",s.modalZ);s.modalOpen=false;}},"×")),
                    s.sErr?h("div",{class:"alert alert-danger"},s.sErr):null,
                    h("form",{class:"stack",onSubmit:async(s,p,e)=>{
                      e.preventDefault();
                      try{
                        await window.__lyn.callServer("create_sprint",[Number(proj.id),s.sName,s.sGoal,s.sStart,s.sEnd]);
                        __pe.swift.z_index_release("modal",s.modalZ);s.modalOpen=false;s.sName="";s.sGoal="";await refresh(s);s.toast="Created sprint";
                      }catch(err){s.sErr=err.message||"Failed";}
                    }},
                      h("label",{class:"field"},h("span",null,"Sprint Name"),h("input",{value:s.sName||"",onInput:(s,p,e)=>{s.sName=e.target.value;}})),
                      h("label",{class:"field"},h("span",null,"Goal"),h("input",{value:s.sGoal||"",onInput:(s,p,e)=>{s.sGoal=e.target.value;}})),
                      h("div",{class:"form-grid-2"},
                        h("label",{class:"field"},h("span",null,"Start Date"),h("input",{type:"date",value:s.sStart,onInput:(s,p,e)=>{s.sStart=e.target.value;}})),
                        h("label",{class:"field"},h("span",null,"End Date"),h("input",{type:"date",value:s.sEnd,onInput:(s,p,e)=>{s.sEnd=e.target.value;}}))
                      ),
                      h("div",{class:"row-between"},
                        h("button",{type:"button",class:"btn btn-ghost",onClick:(s,p,_ev)=>{__pe.swift.z_index_release("modal",s.modalZ);s.modalOpen=false;}},"Cancel"),
                        h("button",{type:"submit",class:"btn btn-primary"},"Create Sprint")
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
            name: "KanbanSprints",
            renderer: { props, ctx in
                guard let u = currentUser() else { try Page.redirect("/login") }
                let code = (props["project"]?.stringValue ?? "SFL").uppercased()
                let data = loadSprintsOverview(projectCode: code)
                Page.title("Sprints & Backlog — SprintFlow")
                _ = ctx.live("data", channel: "sprints", initial: .object(data), rpc: "load_sprints_overview", args: [.string(code)])
                _ = try ctx.context("toast", key: "toast", defaultValue: .string(""))
                _ = ctx.state("dragTaskId", initial: .int(0))
                _ = ctx.state("dropSprintId", initial: .int(-1))
                _ = ctx.state("balLoading", initial: .bool(false))
                _ = ctx.state("balJobId", initial: .int(0))
                _ = ctx.state("modalOpen", initial: .bool(false))
                _ = ctx.state("modalZ", initial: .int(Int64(ZIndex.layer("modal"))))
                _ = ctx.state("sName", initial: .string(""))
                _ = ctx.state("sGoal", initial: .string(""))
                _ = ctx.state("sStart", initial: .string(DemoBootstrap.dateAddingDays(days: 0)))
                _ = ctx.state("sEnd", initial: .string(DemoBootstrap.dateAddingDays(days: 14)))
                _ = ctx.state("sErr", initial: .string(""))
                ctx.setProp("isLead", .bool(Auth.can("manage_board", user: u)))
                return "<div>\(ctx.reactiveBlock(0, "<div class=\"page\"><header class=\"page-head\"><h1>Sprints &amp; Backlog — \(Html.escape(code))</h1></header></div>"))</div>"
            },
            minifiedJs: js,
            isInteractive: true,
            sourceFile: "ui/pages/sprints.lyns"
        ))
    }

    // MARK: - 4. Team (`/team`)

    private static func registerTeamPage() {
        let js = """
        window.__lyn&&window.__lyn.register("KanbanTeam",{
          context:{toast:"toast"},
          live:true,
          blocks:{
            0:(s,p)=>{
              const h=__pe.h;
              const team=s.team||{members:[],lastDigest:""};
              const isLead=!!p.isLead;
              return h("div",{class:"page"},
                h("header",{class:"page-head"},
                  h("div",null,h("h1",null,"Team Capacity & Workload Digest"),h("p",{class:"muted"},"Unassigned: "+String(team.unassignedCount||0)+" task(s) ("+String(team.unassignedPts||0)+" pts) · Sent digests: "+String(team.sentDigestsCount||0)))
                ),
                h("section",{class:"team-grid"},
                  ...(team.members||[]).map(m=>h("div",{class:"panel"},
                    h("div",{class:"row-between"},
                      h("div",{class:"row-gap"},
                        h("span",{class:"avatar",style:{background:m.avatar_color||"#6366f1"}},String(m.name||"U").split(" ").map(x=>x[0]).join("").slice(0,2).toUpperCase()),
                        h("div",null,h("strong",null,m.name),h("div",{class:"muted small"},m.title))
                      ),
                      h("span",{class:"pill pill-"+m.status},String(m.status||"").toUpperCase())
                    ),
                    h("div",{class:"util-bar-wrap"},
                      h("div",{class:"row-between small"},h("span",null,String(m.open_pts||0)+" / "+String(m.capacity_pts||20)+" pts"),h("strong",null,String(m.utilization_pct||0)+"%")),
                      h("div",{class:"progress-track"},h("div",{class:"progress-fill"+(Number(m.utilization_pct)>100?" fill-danger":""),style:{width:String(Math.min(100,Number(m.utilization_pct||0)))+"%"}}))
                    ),
                    h("div",{class:"row-between muted small",style:{"margin-top":"8px"}},
                      h("span",null,"Open: "+String(m.open_tasks||0)+" · Done: "+String(m.done_pts||0)+" pts"),
                      h("span",null,"Urgent: "+String(m.urgent||0)+" · Bugs: "+String(m.bugs||0))
                    )
                  ))
                ),
                h("section",{class:"panel",style:{"margin-top":"16px"}},
                  h("h2",null,"Queueable Email Digest (Lyn Mailer + Queue)"),
                  s.mailErr?h("div",{class:"alert alert-danger"},s.mailErr):null,
                  isLead?h("form",{class:"inline-form",style:{margin:"12px 0"},onSubmit:async(s,p,e)=>{
                    e.preventDefault();s.sending=true;s.mailErr="";
                    try{
                      await window.__lyn.callServer("send_sprint_digest",[s.recipient]);
                      s.team=await window.__lyn.callServer("load_team_workload",[]);
                      s.toast="Queued & delivered digest to "+s.recipient;
                    }catch(err){s.mailErr=err.message||"Failed";}
                    finally{s.sending=false;}
                  }},
                    h("input",{type:"email",value:s.recipient,onInput:(s,p,e)=>{s.recipient=e.target.value;}}),
                    h("button",{type:"submit",class:"btn btn-primary",disabled:s.sending},s.sending?"Sending...":"✉ Queue Digest Email")
                  ):h("p",{class:"muted small"},"Switch to Lead or Admin to send digest emails."),
                  h("pre",{class:"mail-preview"},team.lastDigest||"")
                )
              );
            }
          }
        });
        """
        ComponentRegistry.register(ComponentRegistry.Entry(
            name: "KanbanTeam",
            renderer: { _, ctx in
                guard let u = currentUser() else { try Page.redirect("/login") }
                let team = loadTeamWorkload()
                Page.title("Team & Digest — SprintFlow")
                _ = ctx.live("team", channel: "tasks", initial: .object(team), rpc: "load_team_workload")
                _ = try ctx.context("toast", key: "toast", defaultValue: .string(""))
                _ = ctx.state("recipient", initial: u["email"] ?? .string("maya@sprintflow.io"))
                _ = ctx.state("sending", initial: .bool(false))
                _ = ctx.state("mailErr", initial: .string(""))
                ctx.setProp("isLead", .bool(Auth.can("manage_board", user: u)))
                return "<div>\(ctx.reactiveBlock(0, "<div class=\"page\"><header class=\"page-head\"><h1>Team Capacity &amp; Workload Digest</h1></header></div>"))</div>"
            },
            minifiedJs: js,
            isInteractive: true,
            sourceFile: "ui/pages/team.lyns"
        ))
    }

    // MARK: - 5. Insights (`/insights`)

    private static func registerInsightsPage() {
        let js = """
        window.__lyn&&window.__lyn.register("KanbanInsights",{
          context:{toast:"toast"},
          live:true,
          blocks:{
            0:(s,p)=>{
              const h=__pe.h;
              const d=s.data||{};
              const proj=d.project||{id:1,code:"SFL",name:"SprintFlow Core"};
              const projects=d.projects||[];
              const prios=d.priorities||{};
              const total=Math.max(1,Number(d.totalTasks||1));
              const canExport=__pe.swift.is_allowed("insights.export_csv");
              const canCron=__pe.swift.is_allowed("insights.run_cron")&&!!p.isLead;

              return h("div",{class:"page"},
                h("header",{class:"page-head"},
                  h("div",null,h("h1",null,"Insights, Cron & Audit — "+(proj.name||proj.code)),h("p",{class:"muted"},"Real-time priority metrics, scheduled cron tasks, activity stream, and CSV exports.")),
                  h("div",{class:"head-actions"},
                    ...projects.map(pr=>h("a",{class:"chip"+(pr.code===proj.code?" active":""),href:"/insights?project="+encodeURIComponent(pr.code)},pr.code)),
                    canExport?h("button",{type:"button",class:"btn btn-primary",disabled:s.expLoading,onClick:async(s,p,_ev)=>{
                      s.expLoading=true;
                      try{
                        const r=await window.__lyn.callServer("dispatch_project_export",[Number(proj.id)]);
                        await window.__lyn.callServer("process_kanban_jobs",[3]);
                        s.expJobId=Number(r.jobId||0);
                        s.data=await window.__lyn.callServer("load_insights",[proj.code||"SFL"]);
                        s.toast="Exported CSV (Job #"+s.expJobId+")";
                      }finally{s.expLoading=false;}
                    }},s.expLoading?"Exporting...":"⤓ Export Project CSV (Queue)"):null
                  )
                ),
                Number(s.expJobId)>0?h("div",{class:"alert alert-ok row-between"},
                  h("span",null,"CSV Export Job #"+s.expJobId+" completed."),
                  h("div",{class:"row-gap"},
                    h("a",{class:"btn btn-primary btn-sm",href:"/api/exports/"+s.expJobId+"/download","data-reload":""},"⤓ Download CSV"),
                    h("a",{class:"btn btn-ghost btn-sm",href:"/jobs/"+s.expJobId},"Inspect Job →")
                  )
                ):null,
                h("div",{class:"two-col"},
                  h("section",{class:"panel"},
                    h("h2",null,"Priority Breakdown"),
                    h("div",{class:"bar-list",style:{"margin-top":"12px"}},
                      ...["urgent","high","medium","low"].map(k=>{
                        const cnt=Number(prios[k]||0);
                        const pct=Math.round((cnt/total)*100);
                        return h("div",{class:"bar-row"},
                          h("span",null,k.toUpperCase()),
                          h("div",{class:"progress-track"},h("div",{class:"progress-fill prio-bg-"+k,style:{width:pct+"%"}})),
                          h("span",{class:"muted small"},String(cnt)+" ("+pct+"%)")
                        );
                      })
                    )
                  ),
                  h("section",{class:"panel"},
                    h("div",{class:"row-between"},
                      h("h2",null,"Scheduled Cron Tasks"),
                      canCron?h("button",{type:"button",class:"btn btn-ghost btn-sm",onClick:async(s,p,_ev)=>{
                        const r=await window.__lyn.callServer("trigger_scheduled_tasks",[]);
                        s.data=await window.__lyn.callServer("load_insights",[proj.code||"SFL"]);
                        s.toast="Ran cron tasks: "+((r&&r.ran)||[]).join(", ");
                      }},"▶ Run Now"):null
                    ),
                    h("div",{class:"cron-list",style:{"margin-top":"10px"}},
                      ...(d.scheduledTasks||[]).map(t=>h("div",{class:"cron-row"},
                        h("div",null,h("strong",null,t.name),h("div",{class:"muted small"},t.description)),
                        h("code",{class:"cron-expr"},t.expression)
                      ))
                    )
                  )
                ),
                h("div",{class:"two-col",style:{"margin-top":"16px"}},
                  h("section",{class:"panel"},
                    h("h2",null,"Live Activity Stream"),
                    h("div",{class:"activity-list",style:{"margin-top":"10px"}},
                      ...(d.activities||[]).map(a=>h("div",{class:"activity-row"},
                        h("div",null,h("strong",null,a.actor)," ",a.summary),
                        h("span",{class:"muted small"},a.at)
                      ))
                    )
                  ),
                  h("section",{class:"panel"},
                    h("h2",null,"Recent Background Jobs"),
                    h("div",{class:"activity-list",style:{"margin-top":"10px"}},
                      (d.recentJobs||[]).length===0?h("p",{class:"muted small"},"No jobs dispatched yet."):
                      (d.recentJobs||[]).map(j=>h("div",{class:"activity-row"},
                        h("div",null,h("strong",null,"#"+j.job_id)," · ",j.message||j.status),
                        h("a",{class:"btn btn-ghost btn-sm",href:"/jobs/"+j.job_id},"Inspect")
                      ))
                    )
                  )
                )
              );
            }
          }
        });
        """
        ComponentRegistry.register(ComponentRegistry.Entry(
            name: "KanbanInsights",
            renderer: { props, ctx in
                guard let u = currentUser() else { try Page.redirect("/login") }
                let code = (props["project"]?.stringValue ?? "SFL").uppercased()
                let data = loadInsights(projectCode: code)
                Page.title("Insights & Cron — SprintFlow")
                _ = ctx.live("data", channel: "activities", initial: .object(data), rpc: "load_insights", args: [.string(code)])
                _ = try ctx.context("toast", key: "toast", defaultValue: .string(""))
                _ = ctx.state("expLoading", initial: .bool(false))
                _ = ctx.state("expJobId", initial: .int(0))
                ctx.setProp("isLead", .bool(Auth.can("manage_board", user: u)))
                return "<div>\(ctx.reactiveBlock(0, "<div class=\"page\"><header class=\"page-head\"><h1>Insights, Cron &amp; Audit — \(Html.escape(code))</h1></header></div>"))</div>"
            },
            minifiedJs: js,
            isInteractive: true,
            sourceFile: "ui/pages/insights.lyns"
        ))
    }

    // MARK: - 6. Jobs (`/jobs/{jobId}`) + JobProgressBar

    private static func registerJobsPage() {
        let js = """
        window.__lyn&&window.__lyn.register("KanbanJobs",{
          live:true,
          blocks:{
            0:(s,p)=>{
              const h=__pe.h;
              const j=s.job||{status:"queued",progress:0,message:"Waiting for worker..."};
              const st=j.status||"queued";
              const pct=Number(j.progress||0);
              const res=j.result||{};
              return h("div",{class:"page"},
                h("header",{class:"page-head"},
                  h("div",null,h("h1",null,"Background Job #"+p.jobId),h("p",{class:"muted"},"Durable Queue Job Monitor")),
                  h("div",{class:"head-actions"},
                    h("button",{type:"button",class:"btn btn-primary",onClick:async(s,p,_ev)=>{
                      await window.__lyn.callServer("process_kanban_jobs",[3]);
                      s.job=await window.__lyn.callServer("job_progress",[Number(p.jobId)]);
                    }},"↻ Tick Dev Worker"),
                    h("a",{class:"btn btn-ghost",href:"/"},"← Back to Board")
                  )
                ),
                h("div",{class:"job-box panel"},
                  h("div",{class:"row-between"},
                    h("strong",null,"Durable Queue Job · #"+p.jobId),
                    h("span",{class:"pill pill-"+st},st.toUpperCase()+" · "+pct+"%")
                  ),
                  h("div",{class:"progress-track",style:{margin:"12px 0"}},h("div",{class:"progress-fill",style:{width:pct+"%"}})),
                  h("p",{class:"muted"},j.message||""),
                  res.summary?h("p",{class:"ok-text"},res.summary):null,
                  j.error?h("div",{class:"alert alert-danger"},j.error):null,
                  (res.downloadUrl&&st==="completed")?h("a",{class:"btn btn-primary btn-sm",href:res.downloadUrl,"data-reload":"",style:{"margin-top":"10px"}},"⤓ Download Export CSV"):null
                )
              );
            }
          }
        });
        """
        ComponentRegistry.register(ComponentRegistry.Entry(
            name: "KanbanJobs",
            renderer: { props, ctx in
                let jid = props["jobId"]?.intValue ?? 0
                guard ownsJob(jid) else { try Page.notFound() }
                _ = try? Queue.work(queue: "default", maxJobs: 3)
                var snap = Queue.jobProgress(Int64(jid)) ?? ["job_id": .int(Int64(jid)), "status": .string("queued"), "progress": .int(0), "message": .string("Waiting for worker...")]
                if let resStr = snap["result"]?.stringValue, let parsed = try? LynValue.parseJSON(resStr) {
                    snap["result"] = parsed
                }
                Page.title("Job #\(jid) — SprintFlow")
                ctx.setProp("jobId", .int(Int64(jid)))
                _ = ctx.live("job", channel: "job:\(jid)", initial: .object(snap), rpc: "job_progress", args: [.int(Int64(jid))])
                return "<div>\(ctx.reactiveBlock(0, "<div class=\"page\"><header class=\"page-head\"><h1>Background Job #\(jid)</h1></header></div>"))</div>"
            },
            minifiedJs: js,
            isInteractive: true,
            sourceFile: "ui/pages/jobs.lyns"
        ))
    }

    // MARK: - 7. Login (`/login`) & 8. NotFound

    private static func registerLoginPage() {
        let js = """
        window.__lyn&&window.__lyn.register("KanbanLogin",{
          blocks:{
            0:(s,p)=>{
              const h=__pe.h;
              const users=p.users||[];
              return h("div",{class:"login-card panel"},
                h("div",{class:"brand",style:{"margin-bottom":"16px"}},
                  h("div",{class:"brand-mark"},"SF"),
                  h("div",null,h("div",{class:"brand-name"},"SprintFlow"),h("div",{class:"brand-sub"},"Sign in to your Kanban workspace"))
                ),
                s.error?h("div",{class:"alert alert-danger"},s.error):null,
                h("form",{class:"stack",onSubmit:async(s,p,e)=>{
                  e.preventDefault();s.busy=true;s.error="";
                  try{
                    await window.__lyn.callServer("sign_in_user",[s.email,s.password]);
                    window.__lyn.navigate("/",{reload:true});
                  }catch(err){s.error=err.message||"Sign in failed";}
                  finally{s.busy=false;}
                }},
                  h("label",{class:"field"},h("span",null,"Email"),h("input",{type:"email",value:s.email,onInput:(s,p,e)=>{s.email=e.target.value;}})),
                  h("label",{class:"field"},h("span",null,"Password"),h("input",{type:"password",value:s.password,onInput:(s,p,e)=>{s.password=e.target.value;}})),
                  h("button",{type:"submit",class:"btn btn-primary btn-block",disabled:s.busy},s.busy?"Signing in...":"Sign In")
                ),
                h("hr",{class:"divider"}),
                h("p",{class:"muted small"},"Or switch instantly as a demo persona (password: demo1234):"),
                h("div",{class:"demo-grid"},
                  ...users.map(u=>h("button",{type:"button",class:"demo-btn",onClick:async(s,p,_ev)=>{
                    await window.__lyn.callServer("switch_user",[Number(u.id)]);
                    window.__lyn.navigate("/",{reload:true});
                  }},h("strong",null,u.name),h("span",{class:"muted small"},String(u.role||"").toUpperCase()+" · "+(u.title||""))))
                )
              );
            }
          }
        });
        """
        ComponentRegistry.register(ComponentRegistry.Entry(
            name: "KanbanLogin",
            renderer: { _, ctx in
                Page.title("Sign In — SprintFlow")
                _ = ctx.state("email", initial: .string("maya@sprintflow.io"))
                _ = ctx.state("password", initial: .string("demo1234"))
                _ = ctx.state("error", initial: .string(""))
                _ = ctx.state("busy", initial: .bool(false))
                ctx.setProp("users", .array(demoUsers().map { .object($0) }))
                return "<div>\(ctx.reactiveBlock(0, "<div class=\"login-card panel\"><h1>Sign in to SprintFlow</h1></div>"))</div>"
            },
            minifiedJs: js,
            isInteractive: true,
            sourceFile: "ui/pages/login.lyns"
        ))
    }

    private static func registerNotFoundPage() {
        ComponentRegistry.register(ComponentRegistry.Entry(
            name: "KanbanNotFound",
            renderer: { _, _ in
                Page.title("404 Not Found — SprintFlow")
                return """
                <div class="page">
                  <div class="panel" style="max-width:520px;margin:48px auto;text-align:center;padding:32px">
                    <h1>404 · Board Not Found</h1>
                    <p class="muted" style="margin:12px 0 20px">There is no page at <code>\(Html.escape(Page.path()))</code>.</p>
                    <a class="btn btn-primary" href="/">Return to Kanban Board</a>
                  </div>
                </div>
                """
            },
            minifiedJs: "",
            isInteractive: false,
            sourceFile: "ui/pages/not_found.lyns"
        ))
    }
}
