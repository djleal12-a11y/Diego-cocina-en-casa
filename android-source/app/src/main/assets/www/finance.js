// Finanzas - módulo exclusivo del administrador.
let financeIngredients = [];
let financeRecipes = [];
let financeCosts = [];
let financeExpenses = [];
let financeDraftItems = [];

const finMoney = value => money(Number(value)||0);
const finVal = id => $(id)?.value ?? "";
const finText = value => String(value ?? "").replace(/[&<>"']/g,c=>({"&":"&amp;","<":"&lt;",">":"&gt;",'"':"&quot;","'":"&#39;"}[c]));
const finSetMessage = (id,msg) => { const el=$(id); if(el) el.textContent=msg||""; };

function financeTab(name){
  document.querySelectorAll("[data-fin-tab]").forEach(b=>b.classList.toggle("selected",b.dataset.finTab===name));
  document.querySelectorAll(".finance-panel").forEach(p=>p.hidden=p.id!=="finPanel-"+name);
}
document.querySelectorAll("[data-fin-tab]").forEach(b=>b.addEventListener("click",()=>financeTab(b.dataset.finTab)));

async function financeQuery(table, select="*"){
  const {data,error}=await supabaseClient.from(table).select(select);
  if(error) throw error;
  return data||[];
}

async function renderFinance(){
  if(currentProfile?.role!=="admin") return;
  const from=finVal("financeFrom"), to=finVal("financeTo");
  try{
    const [remoteSales, saleItems, expenses, ingredients, recipes, costs] = await Promise.all([
      financeQuery("sales","id,total,sale_date,voided_at,paid_amount,balance"),
      financeQuery("sale_items","sale_id,product_id,product_name,quantity,unit_price,subtotal,total_cost_snapshot,cost_method_snapshot"),
      financeQuery("general_expenses","expense_date,amount,category"),
      financeQuery("ingredients","id,name,purchase_unit,base_unit,purchase_quantity,base_quantity,purchase_price,unit_cost,is_active"),
      financeQuery("product_recipes","id,product_id,name,version,expected_yield,is_active"),
      financeQuery("product_costs","product_id,method,unit_cost,source_recipe_id,is_active")
    ]);
    financeIngredients=ingredients;
    financeRecipes=recipes;
    financeCosts=costs;
    const validSales=remoteSales.filter(s=>!s.voided_at&&(!from||s.sale_date>=from)&&(!to||s.sale_date<=to));
    const saleIds=new Set(validSales.map(s=>s.id));
    const lines=saleItems.filter(i=>saleIds.has(i.sale_id));
    const revenue=validSales.reduce((a,s)=>a+(Number(s.total)||0),0);
    const collected=validSales.reduce((a,s)=>a+(Number(s.paid_amount)||0),0);
    const pending=validSales.reduce((a,s)=>a+(Number(s.balance)||0),0);
    const uncosted=lines.filter(i=>i.total_cost_snapshot===null||i.total_cost_snapshot===undefined).length;
    const cogs=lines.reduce((a,i)=>a+(Number(i.total_cost_snapshot)||0),0);
    const periodExpenses=expenses.filter(e=>(!from||e.expense_date>=from)&&(!to||e.expense_date<=to));
    financeExpenses=periodExpenses;
    const expenseTotal=periodExpenses.reduce((a,e)=>a+(Number(e.amount)||0),0);
    const complete=uncosted===0;
    const gross=complete?revenue-cogs:null;
    const net=complete?gross-expenseTotal:null;
    $("financeSummary").innerHTML=
      '<div class="stats report-stats finance-kpis">'+
      '<article class="stat"><span>Ingresos por ventas</span><strong>'+finMoney(revenue)+'</strong></article>'+
      '<article class="stat"><span>Costo de ventas</span><strong>'+finMoney(cogs)+'</strong></article>'+
      '<article class="stat"><span>Ganancia bruta</span><strong>'+(complete?finMoney(gross):"Pendiente")+'</strong></article>'+
      '<article class="stat"><span>Gastos generales</span><strong>'+finMoney(expenseTotal)+'</strong></article>'+
      '<article class="stat"><span>Resultado neto estimado</span><strong>'+(complete?finMoney(net):"Pendiente")+'</strong></article>'+
      '<article class="stat"><span>Ventas del período</span><strong>'+validSales.length+'</strong></article>'+
      '<article class="stat"><span>Cobrado de esas ventas</span><strong>'+finMoney(collected)+'</strong></article>'+
      '<article class="stat"><span>Pendiente por cobrar</span><strong>'+finMoney(pending)+'</strong></article></div>'+
      (uncosted?'<div class="finance-warning">'+uncosted+' línea(s) de venta todavía no tienen costo registrado. Completa el costeo para ver una ganancia fiable.</div>':'');
    renderFinanceLists();
    populateFinanceSelects();
    renderProfitability(validSales,lines);
  }catch(err){
    console.error("Finanzas:",err);
    $("financeSummary").innerHTML='<div class="finance-warning">No se pudo cargar la información financiera. '+finText(err.message)+'</div>';
  }
}

function renderProfitability(validSales,lines){
  const byProduct=new Map(),bySale=new Map();
  lines.forEach(line=>{
    const key=line.product_id||line.product_name||"Producto";
    const p=byProduct.get(key)||{name:line.product_name||products.find(x=>x.cloud_id===line.product_id)?.name||"Producto",revenue:0,cost:0,missing:0,units:0};
    p.revenue+=Number(line.subtotal)||0;p.units+=Number(line.quantity)||0;
    if(line.total_cost_snapshot===null||line.total_cost_snapshot===undefined)p.missing++;
    else p.cost+=Number(line.total_cost_snapshot)||0;
    byProduct.set(key,p);
    const sale=bySale.get(line.sale_id)||{revenue:0,cost:0,missing:0,items:0};
    sale.revenue+=Number(line.subtotal)||0;sale.items++;
    if(line.total_cost_snapshot===null||line.total_cost_snapshot===undefined)sale.missing++;
    else sale.cost+=Number(line.total_cost_snapshot)||0;
    bySale.set(line.sale_id,sale);
  });
  const productsSorted=[...byProduct.values()].sort((a,b)=>b.revenue-a.revenue);
  $("productProfitability").innerHTML=productsSorted.length?productsSorted.map(p=>{
    const profit=p.missing?null:p.revenue-p.cost;
    const margin=profit===null||p.revenue<=0?null:profit/p.revenue*100;
    return '<div class="row-card"><div><strong>'+finText(p.name)+'</strong><small>'+p.units+' unidad(es) vendidas · '+(p.missing?'Costo pendiente':(margin===null?'Sin margen':('Margen '+margin.toFixed(1)+'%')))+'</small></div><strong>'+(profit===null?'Pendiente':finMoney(profit))+'</strong></div>';
  }).join(""):'<p class="muted">No hay ventas en este período.</p>';
  const saleRows=[...validSales].sort((a,b)=>String(b.sale_date).localeCompare(String(a.sale_date)));
  $("saleProfitability").innerHTML=saleRows.length?saleRows.map(s=>{
    const v=bySale.get(s.id)||{revenue:Number(s.total)||0,cost:0,missing:1,items:0};
    const profit=v.missing?null:v.revenue-v.cost;
    return '<div class="row-card"><div><strong>'+finText(s.sale_date)+' · '+v.items+' línea(s)</strong><small>Venta '+finText(String(s.id).slice(0,8))+'</small></div><strong>'+(profit===null?'Costo pendiente':finMoney(profit))+'</strong></div>';
  }).join(""):'<p class="muted">No hay ventas en este período.</p>';
}

function renderFinanceLists(){
  const costList=$("productCostList");
  const activeCosts=financeCosts.filter(c=>c.is_active);
  costList.innerHTML=activeCosts.length?activeCosts.map(c=>{
    const p=products.find(x=>x.cloud_id===c.product_id);
    return '<div class="row-card"><div><strong>'+finText(p?.name||"Producto")+'</strong><small>Método: '+(c.method==="manual"?"Manual":"Receta")+'</small></div><strong>'+finMoney(c.unit_cost)+'</strong></div>';
  }).join(""):'<p class="muted">Todavía no has configurado costos.</p>';

  $("ingredientList").innerHTML=financeIngredients.length?financeIngredients.filter(i=>i.is_active).map(i=>
    '<div class="row-card"><div><strong>'+finText(i.name)+'</strong><small>'+Number(i.purchase_quantity)+' '+finText(i.purchase_unit)+' → '+Number(i.base_quantity)+' '+finText(i.base_unit)+'</small></div><div class="row-actions"><strong>'+(new Intl.NumberFormat('es-CO',{minimumFractionDigits:2,maximumFractionDigits:4}).format(Number(i.unit_cost)||0))+' COP / '+finText(i.base_unit)+'</strong><button class="small-btn" data-edit-ingredient="'+i.id+'">Editar</button></div></div>'
  ).join(""):'<p class="muted">Agrega el primer ingrediente.</p>';
  $("ingredientList").querySelectorAll("[data-edit-ingredient]").forEach(b=>b.onclick=()=>{
    const i=financeIngredients.find(x=>x.id===b.dataset.editIngredient);if(!i)return;
    $("ingredientId").value=i.id;$("ingredientName").value=i.name;$("ingredientPurchaseUnit").value=i.purchase_unit;
    $("ingredientBaseUnit").value=i.base_unit;$("ingredientPurchaseQty").value=i.purchase_quantity;
    $("ingredientBaseQty").value=i.base_quantity;$("ingredientPrice").value=i.purchase_price;$("ingredientNotes").value=i.notes||"";
    $("ingredientSaveBtn").textContent="Actualizar ingrediente";
  });

  $("expenseList").innerHTML=financeExpenses.length?financeExpenses.slice().sort((a,b)=>String(b.expense_date).localeCompare(String(a.expense_date))).map(e=>'<div class="row-card"><div><strong>'+finText(e.category)+'</strong><small>'+finText(e.expense_date)+' · '+finText(e.description)+'</small></div><strong>'+finMoney(e.amount)+'</strong></div>').join(""):'<p class="muted">No hay gastos registrados en este período.</p>';
  $("recipeList").innerHTML=financeRecipes.filter(r=>r.is_active).length?financeRecipes.filter(r=>r.is_active).map(r=>{
    const p=products.find(x=>x.cloud_id===r.product_id);
    return '<div class="row-card"><div><strong>'+finText(r.name)+' · v'+r.version+'</strong><small>'+finText(p?.name||"Producto")+' · Rendimiento esperado: '+(r.expected_yield||"No definido")+'</small></div><span class="pill available">Activa</span></div>';
  }).join(""):'<p class="muted">Todavía no hay recetas.</p>';
}

function populateFinanceSelects(){
  const productOptions=products.filter(p=>p.cloud_id).map(p=>'<option value="'+p.cloud_id+'">'+finText(p.name)+'</option>').join("");
  ["costProduct","recipeProduct"].forEach(id=>{const el=$(id);if(!el)return;const old=el.value;el.innerHTML='<option value="">Selecciona producto</option>'+productOptions;if([...el.options].some(o=>o.value===old))el.value=old;});
  const ingredientOptions=financeIngredients.filter(i=>i.is_active).map(i=>'<option value="'+i.id+'">'+finText(i.name)+' ('+finText(i.base_unit)+')</option>').join("");
  $("recipeIngredient").innerHTML='<option value="">Selecciona ingrediente</option>'+ingredientOptions;
  $("costRecipe").innerHTML='<option value="">Selecciona receta</option>'+financeRecipes.filter(r=>r.is_active).map(r=>'<option value="'+r.id+'">'+finText(r.name)+' · '+finText(products.find(p=>p.cloud_id===r.product_id)?.name||"Producto")+'</option>').join("");
  $("productionRecipe").innerHTML='<option value="">Selecciona receta activa</option>'+financeRecipes.filter(r=>r.is_active).map(r=>'<option value="'+r.id+'">'+finText(r.name)+' · '+finText(products.find(p=>p.cloud_id===r.product_id)?.name||"Producto")+'</option>').join("");
}

$("financeFrom").value=today().slice(0,7)+"-01";
$("financeTo").value=today();
$("financeFrom").addEventListener("change",renderFinance);
$("financeTo").addEventListener("change",renderFinance);

$("costMethod").addEventListener("change",()=>{
  $("manualCostFields").hidden=finVal("costMethod")!=="manual";
  $("recipeCostFields").hidden=finVal("costMethod")!=="recipe";
});
$("costForm").addEventListener("submit",async e=>{
  e.preventDefault();
  if(currentProfile?.role!=="admin")return;
  const productId=finVal("costProduct"),method=finVal("costMethod");
  const unitCost=Number(method==="manual"?finVal("manualUnitCost"):finVal("recipeInitialCost"))||0;
  const recipeId=method==="recipe"?finVal("costRecipe"):null;
  if(!productId||(method==="recipe"&&!recipeId)){toast("Selecciona el producto y la receta.");return;}
  try{
    const {error}=await supabaseClient.rpc("set_product_cost",{p_product_id:productId,p_method:method,p_unit_cost:unitCost,p_source_recipe_id:recipeId||null});
    if(error)throw error;
    $("costForm").reset();$("manualCostFields").hidden=false;$("recipeCostFields").hidden=true;
    await renderFinance();toast("Método y costo del producto guardados.");
  }catch(err){toast(err.message||"No se pudo guardar el costo.");}
});

$("ingredientForm").addEventListener("submit",async e=>{
  e.preventDefault();if(currentProfile?.role!=="admin")return;
  const id=finVal("ingredientId");
  const payload={name:finVal("ingredientName").trim(),purchase_unit:finVal("ingredientPurchaseUnit"),base_unit:finVal("ingredientBaseUnit"),purchase_quantity:Number(finVal("ingredientPurchaseQty")),base_quantity:Number(finVal("ingredientBaseQty")),purchase_price:Number(finVal("ingredientPrice")),notes:finVal("ingredientNotes").trim()||null};
  if(!payload.name||!payload.purchase_unit||!payload.base_unit||payload.purchase_quantity<=0||payload.base_quantity<=0||payload.purchase_price<0){toast("Revisa los datos del ingrediente.");return;}
  try{
    let request=supabaseClient.from("ingredients");
    request=id?request.update(payload).eq("id",id):request.insert(payload);
    const {error}=await request;if(error)throw error;
    $("ingredientForm").reset();$("ingredientId").value="";$("ingredientSaveBtn").textContent="Guardar ingrediente";
    await renderFinance();toast(id?"Ingrediente actualizado.":"Ingrediente registrado.");
  }catch(err){toast(err.message||"No se pudo guardar el ingrediente.");}
});
$("ingredientCancelBtn").onclick=()=>{$("ingredientForm").reset();$("ingredientId").value="";$("ingredientSaveBtn").textContent="Guardar ingrediente";};

$("addRecipeIngredient").onclick=()=>{
  const id=finVal("recipeIngredient"),quantity=Number(finVal("recipeIngredientQty"));
  const ingredient=financeIngredients.find(i=>i.id===id);
  if(!ingredient||quantity<=0){toast("Selecciona un ingrediente y una cantidad válida.");return;}
  if(financeDraftItems.some(x=>x.ingredient_id===id)){toast("Ese ingrediente ya está en la receta.");return;}
  financeDraftItems.push({ingredient_id:id,quantity_base:quantity,name:ingredient.name,unit:ingredient.base_unit});
  renderRecipeDraft();
};
function renderRecipeDraft(){
  $("recipeDraft").innerHTML=financeDraftItems.length?financeDraftItems.map((x,i)=>
    '<div class="row-card"><div><strong>'+finText(x.name)+'</strong><small>'+x.quantity_base+' '+finText(x.unit)+'</small></div><button type="button" class="small-btn danger-btn" data-remove-recipe-item="'+i+'">Quitar</button></div>'
  ).join(""):'<p class="muted">Añade los ingredientes que componen esta receta.</p>';
  $("recipeDraft").querySelectorAll("[data-remove-recipe-item]").forEach(b=>b.onclick=()=>{financeDraftItems.splice(Number(b.dataset.removeRecipeItem),1);renderRecipeDraft();});
}
$("recipeForm").addEventListener("submit",async e=>{
  e.preventDefault();if(currentProfile?.role!=="admin")return;
  if(!financeDraftItems.length){toast("Agrega al menos un ingrediente.");return;}
  const payload={p_product_id:finVal("recipeProduct"),p_name:finVal("recipeName").trim(),p_expected_yield:finVal("recipeExpectedYield")?Number(finVal("recipeExpectedYield")):null,p_notes:finVal("recipeNotes").trim()||null,p_items:financeDraftItems.map(({ingredient_id,quantity_base})=>({ingredient_id,quantity_base}))};
  if(!payload.p_product_id){toast("Selecciona el producto asociado.");return;}
  try{
    const {error}=await supabaseClient.rpc("save_product_recipe",payload);if(error)throw error;
    $("recipeForm").reset();financeDraftItems=[];renderRecipeDraft();await renderFinance();toast("Receta guardada como nueva versión.");
  }catch(err){toast(err.message||"No se pudo guardar la receta.");}
});

$("productionForm").addEventListener("submit",async e=>{
  e.preventDefault();if(currentProfile?.role!=="admin")return;
  const recipeId=finVal("productionRecipe"),actualYield=Number(finVal("productionActualYield")),extra=Number(finVal("productionExtraCost"))||0;
  if(!recipeId||!Number.isInteger(actualYield)||actualYield<=0){toast("Selecciona una receta e indica el rendimiento real en unidades enteras.");return;}
  try{
    const {data,error}=await supabaseClient.rpc("complete_production_batch",{p_recipe_id:recipeId,p_actual_yield:actualYield,p_additional_direct_cost:extra,p_notes:finVal("productionNotes").trim()||null});
    if(error)throw error;
    await pullCloudData();await renderFinance();$("productionForm").reset();
    const result=Array.isArray(data)?data[0]:data;
    toast("Producción registrada: "+(result?.actual_yield||actualYield)+" unidades. Inventario actualizado.");
  }catch(err){toast(err.message||"No se pudo registrar la producción.");}
});

$("expenseForm").addEventListener("submit",async e=>{
  e.preventDefault();if(currentProfile?.role!=="admin")return;
  const payload={expense_date:finVal("expenseDate")||today(),category:finVal("expenseCategory"),description:finVal("expenseDescription").trim(),amount:Number(finVal("expenseAmount")),payment_method:finVal("expenseMethod")||null,notes:finVal("expenseNotes").trim()||null};
  if(!payload.category||!payload.description||!Number.isInteger(payload.amount)||payload.amount<=0){toast("Completa categoría, descripción y un valor entero positivo.");return;}
  try{
    const {error}=await supabaseClient.from("general_expenses").insert(payload);if(error)throw error;
    $("expenseForm").reset();$("expenseDate").value=today();await renderFinance();toast("Gasto general registrado.");
  }catch(err){toast(err.message||"No se pudo registrar el gasto.");}
});
$("expenseDate").value=today();

const financeOriginalApplyRoleUI=applyRoleUI;
applyRoleUI=function(){
  financeOriginalApplyRoleUI();
  const admin=currentProfile?.role==="admin";
  $("finance").hidden=!admin;
  document.querySelector('[data-view="finance"]').hidden=!admin;
  if(!admin&&document.querySelector(".view.active")?.id==="finance")go("dashboard");
};
const financeOriginalGo=go;
go=function(view){
  financeOriginalGo(view);
  if(view==="finance"&&currentProfile?.role==="admin"){financeTab("costs");renderFinance();}
};
