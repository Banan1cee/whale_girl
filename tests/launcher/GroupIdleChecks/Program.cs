using System;
using System.IO;
using System.Linq;
using System.Reflection;
using System.Text.Json;
using System.Threading.Tasks;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Markup;
using System.Windows.Media;
using System.Windows.Media.Imaging;
using System.Windows.Threading;
using System.Xml.Linq;
using WhaleLauncher;
using WhaleLauncher.Views;

internal static class Program
{
    [STAThread]
    private static int Main(string[] args)
    {
        var root = Path.Combine(Path.GetTempPath(), "whale-group-idle-ui-" + Guid.NewGuid().ToString("N"));
        Directory.CreateDirectory(Path.Combine(root,"data"));
        var source = Path.Combine(Directory.GetCurrentDirectory(),"src");
        foreach (var file in Directory.EnumerateFiles(source,"*",SearchOption.AllDirectories))
        {
            var target=Path.Combine(root,"src",Path.GetRelativePath(source,file));
            Directory.CreateDirectory(Path.GetDirectoryName(target));File.Copy(file,target);
        }
        File.Copy(Path.Combine(Directory.GetCurrentDirectory(),"package.json"),Path.Combine(root,"package.json"));
        var app = new Application { ShutdownMode = ShutdownMode.OnExplicitShutdown };
        try
        {
            using var resource = typeof(Program).Assembly.GetManifestResourceStream("SmokeAppResources.xaml");
            var doc = XDocument.Load(resource);
            XNamespace ns = "http://schemas.microsoft.com/winfx/2006/xaml/presentation";
            app.Resources = (ResourceDictionary)XamlReader.Parse(new XElement(ns + "ResourceDictionary",
                doc.Root.Attributes().Where(x => x.IsNamespaceDeclaration),
                doc.Root.Element(ns + "Application.Resources").Elements()).ToString());
            File.WriteAllText(Path.Combine(root,"data","config.json"), """
                {"care":{"enabled":false},"groupIdle":{"enabled":true,"groups":["a@chatroom","b@chatroom"],"silenceMinutes":75,"cooldownMinutes":180,"maxPerDay":3,"windows":["10:00-22:00"]},"group":{"freeChatGroups":["b@chatroom"]}}
                """);
            System.Threading.SynchronizationContext.SetSynchronizationContext(new DispatcherSynchronizationContext());
            var sup = new RuntimeSupervisor(root);
            var page = new ReminderPage(sup);
            T Get<T>(string name) => (T)page.FindName(name);
            Task Invoke(string name) => (Task)typeof(ReminderPage).GetMethod(name,BindingFlags.Instance|BindingFlags.NonPublic).Invoke(page,null);
            Pump(Invoke("LoadCareAsync"));
            Require(Get<CheckBox>("ChkGroupIdle").IsChecked == true,"idle must load independently of disabled care");
            Require(Get<NumberField>("TxtIdleSilence").Text == "75","silence setting not loaded");
            var picker=(ContactCheckList)Get<ContentControl>("IdleGroupsHost").Content;
            using var mixed=JsonDocument.Parse("[\"a@chatroom\",\"friend\",\"b@chatroom\"]");
            picker.SetValue(mixed.RootElement);
            var chosen=(System.Collections.Generic.List<string>)typeof(ContactCheckList).GetField("_chosen",BindingFlags.Instance|BindingFlags.NonPublic).GetValue(picker);
            Require(chosen.SequenceEqual(new[]{"a@chatroom","b@chatroom"}),"group picker accepted private contact");
            Get<NumberField>("TxtIdleSilence").Text="90";
            var save=(Task<bool>)Invoke("SaveIdleAsync");Pump(save);Require(save.Result,"offline save failed");
            using var saved=JsonDocument.Parse(File.ReadAllText(Path.Combine(root,"data","config.json")));
            Require(saved.RootElement.GetProperty("groupIdle").GetProperty("silenceMinutes").GetInt32()==90,"changed value not persisted");
            Require(saved.RootElement.GetProperty("groupIdle").GetProperty("groups").GetArrayLength()==2,"timing save lost group selection");
            var card=Get<Border>("SectionCare");((Panel)card.Parent).Children.Remove(card);
            ((StackPanel)card.Child).Children.OfType<Expander>().Single().IsExpanded=true;
            var canvas=new Border { Background=(Brush)app.FindResource("Bg"),Padding=new Thickness(18),Child=card,Width=800 };
            canvas.Measure(new Size(800,double.PositiveInfinity));canvas.Arrange(new Rect(new Point(),canvas.DesiredSize));canvas.UpdateLayout();
            var image=new RenderTargetBitmap(800,(int)Math.Ceiling(canvas.ActualHeight),96,96,PixelFormats.Pbgra32);image.Render(canvas);
            var output=Path.GetFullPath(args[0]);Directory.CreateDirectory(Path.GetDirectoryName(output));
            using(var stream=File.Create(output)){var encoder=new PngBitmapEncoder();encoder.Frames.Add(BitmapFrame.Create(image));encoder.Save(stream);}
            Console.WriteLine("Group idle WPF load/save/filter/render passed: " + output);
            return 0;
        }
        catch(Exception e){Console.Error.WriteLine(e);return 1;}
        finally {app.Shutdown();Directory.Delete(root,true);}
    }
    private static void Require(bool value,string message){if(!value)throw new Exception(message);}
    private static void Pump(Task task)
    {
        var frame=new DispatcherFrame();
        task.ContinueWith(_=>Application.Current.Dispatcher.BeginInvoke(new Action(()=>frame.Continue=false)));
        Dispatcher.PushFrame(frame);task.GetAwaiter().GetResult();
    }
}
